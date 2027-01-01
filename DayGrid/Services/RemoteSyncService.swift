import DayGridCore
import Foundation
import Observation
import SwiftData
import UIKit

/// Claude 연결용 중계 서버와 맞춘다(docs/MCP.md). 사용자가 설정에서 연결했을 때만 돈다.
///
/// 한 번의 동기화: Claude의 변경 받기 → 반영하고 저장 → 사본과 반영 결과 올리기.
/// 원본은 앱이다. 서버에는 사본만 두고, 서버에 문제가 있어도 앱의 일정은 그대로다.
///
/// 부르는 때: 앱 시작과 활성화, 데이터 저장(2초 모음), iCloud에서 받은 뒤, 앱에서 나갈 때, 백그라운드 새로 고침.
/// 키와 일정 내용은 로그에 남기지 않는다.
@MainActor
@Observable
final class RemoteSyncService {
    static let shared = RemoteSyncService()

    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// 연결했는지
    private(set) var isEnabled: Bool
    /// 연결한 서버. 끊어도 다시 연결할 때 쓰도록 남긴다.
    private(set) var serverURL: URL?
    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    private(set) var failure: RemoteSyncFailure?
    /// 최근에 반영하지 못한 변경(새것부터)
    private(set) var problems: [RemoteProblem]

    /// 앱이 만든 저장소
    @ObservationIgnored var container: ModelContainer?
    /// 테스트 실행에서는 끈다(`LaunchOptions.usesCloudSync`).
    @ObservationIgnored var isAllowed = true

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyStore: RemoteKeyStore
    @ObservationIgnored private let send: Send
    @ObservationIgnored private let now: () -> Date

    /// 마지막으로 올린 내용. 같으면 다시 올리지 않는다.
    @ObservationIgnored private var lastSnapshot: RemoteSnapshot?
    /// 반영했지만 서버에 아직 알리지 못한 결과. 앱이 꺼져도 남도록 저장한다.
    @ObservationIgnored private var unsentResults: [RemoteResult]
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    /// 끊는 동안에는 새로 시작하지 않는다. 사본을 지운 뒤에 다시 올리지 않게 한다.
    @ObservationIgnored private var isDisconnecting = false
    @ObservationIgnored private var wantsPull = false
    @ObservationIgnored private var wantsPush = false

    /// 내용이 그대로여도 이만큼 지났으면 올린다. Claude가 보는 "마지막 동기화"가 낡지 않게 한다.
    static let refreshInterval: TimeInterval = 3600
    /// 한 번에 주고받는 횟수. 올리는 사이 새 변경이 오면 이어서 반영한다.
    private static let maximumRounds = 3
    private static let maximumProblems = 5

    private enum Keys {
        static let isEnabled = "remoteSync.isEnabled"
        static let serverURL = "remoteSync.serverURL"
        static let lastSync = "remoteSync.lastSync"
        static let timeZone = "remoteSync.timeZone"
        static let results = "remoteSync.unsentResults"
        static let problems = "remoteSync.problems"
    }

    init(
        defaults: UserDefaults = .standard,
        keyStore: RemoteKeyStore = .keychain,
        now: @escaping () -> Date = { Date() },
        send: @escaping Send = { try await RemoteSyncService.session.data(for: $0) }
    ) {
        self.defaults = defaults
        self.keyStore = keyStore
        self.now = now
        self.send = send
        isEnabled = defaults.bool(forKey: Keys.isEnabled)
        serverURL = defaults.string(forKey: Keys.serverURL).flatMap(RemoteServer.baseURL(from:))
        lastSync = defaults.object(forKey: Keys.lastSync) as? Date
        unsentResults = Self.load([RemoteResult].self, Keys.results, from: defaults)
        problems = Self.load([RemoteProblem].self, Keys.problems, from: defaults)
    }

    /// 일정 내용이 디스크 캐시에 남지 않게 한다.
    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration)
    }()

    // MARK: - 연결

    /// 서버에 물어 키가 맞으면 연결하고 처음 동기화한다. 사용자가 보낼 내용에 동의한 뒤에 부른다.
    func connect(address: String, key: String) async {
        failure = nil
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAllowed else { return failure = .testRun }
        guard let url = RemoteServer.baseURL(from: address) else { return failure = .invalidURL }
        guard key.count >= RemoteServer.minimumKeyLength else { return failure = .keyTooShort }
        isSyncing = true
        do {
            _ = try await request("GET", url: url, key: key)
        } catch {
            isSyncing = false
            failure = Self.failure(from: error)
            return
        }
        isSyncing = false
        guard keyStore.write(key) else { return failure = .keychain }
        forget()
        serverURL = url
        defaults.set(url.absoluteString, forKey: Keys.serverURL)
        setEnabled(true)
        await sync()
    }

    /// 연결을 끊는다. `erasing`이면 서버의 사본과 대기 중인 변경도 지운다. 지우지 못하면 연결을 그대로 둔다.
    func disconnect(erasing: Bool) async {
        isDisconnecting = true
        defer { isDisconnecting = false }
        pendingSync?.cancel()
        running?.cancel()
        await running?.value
        failure = nil
        if erasing {
            guard let serverURL, let key = keyStore.read() else { return failure = .keychain }
            isSyncing = true
            defer { isSyncing = false }
            do {
                _ = try await request("DELETE", url: serverURL, key: key)
            } catch {
                failure = Self.failure(from: error)
                return
            }
        }
        setEnabled(false)
        forget()
        _ = keyStore.write(nil)
    }

    private func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Keys.isEnabled)
    }

    /// 앞 연결의 기록을 지운다.
    private func forget() {
        lastSnapshot = nil
        lastSync = nil
        defaults.removeObject(forKey: Keys.lastSync)
        defaults.removeObject(forKey: Keys.timeZone)
        setUnsentResults([])
        setProblems([])
    }

    // MARK: - 동기화

    /// 맞춘다. `onlyIfChanged`면 올릴 내용이 달라졌을 때만 통신한다. 이미 돌고 있으면 끝난 뒤 이어서 한다.
    func sync(onlyIfChanged: Bool = false) async {
        guard isAllowed, isEnabled, !isDisconnecting, container != nil else { return }
        if onlyIfChanged {
            wantsPush = true
        } else {
            wantsPull = true
        }
        if running == nil {
            running = Task {
                while !Task.isCancelled, wantsPull || wantsPush {
                    let pull = wantsPull
                    wantsPull = false
                    wantsPush = false
                    await syncOnce(pull: pull)
                }
                wantsPull = false
                wantsPush = false
                running = nil
            }
        }
        await running?.value
    }

    /// 저장이 연달아 일어날 때 잠깐 모았다가 한 번만 한다.
    func scheduleSync(after delay: Duration = .seconds(2)) {
        guard isAllowed, isEnabled else { return }
        pendingSync?.cancel()
        pendingSync = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await sync(onlyIfChanged: true)
        }
    }

    /// 앱에서 나갈 때 마지막 수정까지 올린다. 그동안 iOS가 앱을 멈추지 않게 부탁한다.
    func syncBeforeSuspending() {
        guard isAllowed, isEnabled else { return }
        pendingSync?.cancel()
        let time = BackgroundTime()
        time.begin()
        Task {
            await sync(onlyIfChanged: true)
            time.end()
        }
    }

    private func syncOnce(pull: Bool) async {
        guard let context = container?.mainContext, let url = serverURL else { return }
        do {
            guard try pull || needsUpload(RemoteSnapshot.make(in: context, now: now())) else { return }
            // 앱 키를 읽지 못하면(재시동 뒤 잠금을 풀지 않음) 다음에 다시 한다.
            guard let key = keyStore.read() else { throw RemoteSyncFailure.keychain }
            isSyncing = true
            defer { isSyncing = false }

            var commands = try await request("GET", url: url, key: key)
            for _ in 0..<Self.maximumRounds {
                try apply(commands, in: context)
                let snapshot = try RemoteSnapshot.make(in: context, now: now())
                guard needsUpload(snapshot) else { break }
                let results = unsentResults
                commands = try await request("POST", url: url, key: key, body: snapshot.body(results: results))
                lastSnapshot = snapshot
                defaults.set(snapshot.timeZone, forKey: Keys.timeZone)
                setUnsentResults(unsentResults.filter { !results.contains($0) })
                lastSync = now()
                defaults.set(lastSync, forKey: Keys.lastSync)
                if commands.isEmpty { break }
            }
            failure = nil
        } catch {
            // 연결을 끊느라 멈춘 것은 오류가 아니다.
            guard !Task.isCancelled else { return }
            failure = Self.failure(from: error)
        }
    }

    private func needsUpload(_ snapshot: RemoteSnapshot) -> Bool {
        guard unsentResults.isEmpty, snapshot == lastSnapshot, let lastSync else { return true }
        return abs(now().timeIntervalSince(lastSync)) >= Self.refreshInterval
    }

    /// 변경을 반영하고 저장한 다음, 결과를 기기에 적는다.
    /// 먼저 적으면 저장하기 전에 앱이 꺼졌을 때 변경을 잃는다. 나중에 적으면 다시 반영하게 되지만 결과가 같다.
    private func apply(_ commands: [RemoteCommand], in context: ModelContext) throws {
        let handled = Set(unsentResults.map(\.seq))
        let new = commands.filter { !handled.contains($0.seq) }
        guard !new.isEmpty else { return }
        let timeZone = defaults.string(forKey: Keys.timeZone).flatMap { TimeZone(identifier: $0) } ?? .current

        // 되돌릴 때 사용자가 막 고친 것까지 잃지 않도록 먼저 저장한다.
        if context.hasChanges {
            try context.save()
        }
        let results: [RemoteResult]
        do {
            results = try RemoteCommandApplier(context: context, timeZone: timeZone).apply(new)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        setUnsentResults(unsentResults + results)

        let titles = Dictionary(new.map { ($0.seq, $0.title) }, uniquingKeysWith: { first, _ in first })
        let failed = results
            .filter { $0.status != .applied }
            .map { RemoteProblem(seq: $0.seq, title: titles[$0.seq] ?? "", status: $0.status) }
        if !failed.isEmpty {
            setProblems(Array((failed.reversed() + problems).prefix(Self.maximumProblems)))
        }
    }

    // MARK: - 통신

    private func request(_ method: String, url: URL, key: String, body: Data? = nil) async throws -> [RemoteCommand] {
        var request = URLRequest(url: url.appending(path: "sync"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await send(request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw RemoteSyncFailure.unexpectedResponse }
        if let failure = RemoteSyncFailure(status: response.statusCode, body: data) {
            throw failure
        }
        do {
            return try RemoteCommand.decodeList(data)
        } catch {
            throw RemoteSyncFailure.unexpectedResponse
        }
    }

    private static func failure(from error: any Error) -> RemoteSyncFailure {
        switch error {
        case let failure as RemoteSyncFailure: failure
        case is URLError: .network
        default: .storage
        }
    }

    // MARK: - 기기에 남기는 것

    private func setUnsentResults(_ results: [RemoteResult]) {
        unsentResults = results
        store(results, Keys.results)
    }

    private func setProblems(_ problems: [RemoteProblem]) {
        self.problems = problems
        store(problems, Keys.problems)
    }

    private func store<Value: Encodable>(_ values: [Value], _ key: String) {
        if values.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(try? JSONEncoder().encode(values), forKey: key)
        }
    }

    private static func load<Value: Decodable>(_ type: [Value].Type, _ key: String, from defaults: UserDefaults) -> [Value] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) } ?? []
    }
}

/// 앱이 백그라운드로 간 뒤에도 잠깐 일할 시간
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "daygrid.remoteSync") {
            MainActor.assumeIsolated { self.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
