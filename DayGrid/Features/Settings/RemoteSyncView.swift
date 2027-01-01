import DayGridCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 설정 → "Claude 연결 (MCP 서버)". 사용자가 직접 마련한 중계 서버에 연결한다(docs/MCP.md).
///
/// 기본은 꺼져 있다. 일정이 iCloud 밖으로 나가므로, 무엇을 어디로 보내는지 알리고 동의를 받은 뒤에만 연결한다.
struct RemoteSyncView: View {
    private let service = RemoteSyncService.shared
    @State private var address = ""
    @State private var key = ""
    @State private var copiedKey = false
    @State private var isAskingConsent = false
    @State private var isAskingDisconnect = false

    var body: some View {
        List {
            if service.isEnabled {
                statusSection
                if !service.problems.isEmpty {
                    problemSection
                }
                disconnectSection
            } else {
                introSection
                serverSection
                connectSection
            }
        }
        .navigationTitle("Claude 연결")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if address.isEmpty {
                address = service.serverURL?.absoluteString ?? ""
            }
        }
    }

    // MARK: - 연결 전

    private var introSection: some View {
        Section {
            Text("직접 마련한 DayGrid 서버(MCP)에 연결하면, Claude에서 일정과 할일을 보고 더하고 고칠 수 있습니다.")
        } footer: {
            Text("서버가 없으면 쓰지 않아도 됩니다. 반복 할일, 생일, 개인 휴일은 보내지 않습니다. 여러 기기를 쓰면 iPhone 한 대에서만 연결해 주세요.")
        }
    }

    private var serverSection: some View {
        Section {
            TextField("https://…/daygrid", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("서버 주소")
                .accessibilityIdentifier("remote.url")
            SecureField("앱 키", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("remote.key")
            Button(copiedKey ? "복사했습니다" : "새 키 만들어 복사") {
                makeKey()
            }
        } header: {
            Text("서버")
        } footer: {
            Text("새 키를 만들었으면 서버의 DAYGRID_APP_KEY에 붙여 넣은 다음 연결하세요. 복사한 키는 10분 뒤 클립보드에서 지워집니다.")
        }
    }

    private var connectSection: some View {
        Section {
            Button {
                isAskingConsent = true
            } label: {
                HStack {
                    Text("연결")
                    if service.isSyncing {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(address.isEmpty || key.isEmpty || service.isSyncing)
            .accessibilityIdentifier("remote.connect")
            .alert("일정을 이 서버로 보낼까요?", isPresented: $isAskingConsent) {
                Button("취소", role: .cancel) {}
                Button("동의하고 연결") {
                    Task {
                        await service.connect(address: address, key: key)
                        if service.isEnabled {
                            key = ""
                            copiedKey = false
                        }
                    }
                }
            } message: {
                Text("일정과 할일의 제목, 날짜, 본문, 알림 설정, 카테고리를 \(host)에 저장합니다. 이 서버에 연결한 Claude(Anthropic)가 내용을 읽고 바꿀 수 있습니다. 언제든지 끊고 서버의 사본을 지울 수 있습니다.")
            }
            failureText
        }
    }

    /// 동의 문구에 보일 받는 곳
    private var host: String {
        RemoteServer.baseURL(from: address)?.host() ?? "적은 서버"
    }

    private func makeKey() {
        key = RemoteServer.makeKey()
        // 다른 기기의 클립보드로 넘기지 않고, 잠시 뒤 지운다.
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: key]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)]
        )
        copiedKey = true
    }

    // MARK: - 연결 뒤

    private var statusSection: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                LabeledContent("상태", value: statusText(now: context.date))
            }
            failureText
            Button("지금 동기화") {
                Task { await service.sync() }
            }
            .disabled(service.isSyncing)
        } header: {
            Text(service.serverURL?.host() ?? "서버")
        } footer: {
            Text("Claude가 바꾼 내용은 앱을 열 때 들어옵니다. 앱을 열지 않아도 가끔 백그라운드에서 들어오지만, 시점은 iOS가 정합니다. 그래서 Claude가 넣은 가까운 일정의 알림은 늦을 수 있습니다.\n서버에는 \(RemoteSnapshot.pastDays)일 전부터 1년 뒤까지의 일정과, 끝내지 않은 지난 할일, \"나중에\" 목록을 둡니다.")
        }
    }

    private func statusText(now: Date) -> String {
        if service.isSyncing {
            return "동기화 중"
        }
        guard let lastSync = service.lastSync else { return "아직 동기화하지 않음" }
        return "최근 동기화: \(CloudSyncState.relativeText(from: lastSync, to: now))"
    }

    private var problemSection: some View {
        Section("반영하지 않은 변경") {
            ForEach(service.problems) { problem in
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.title)
                    Text(problem.koreanReason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var disconnectSection: some View {
        Section {
            Button("연결 끊기", role: .destructive) {
                isAskingDisconnect = true
            }
            .confirmationDialog("Claude 연결을 끊을까요?", isPresented: $isAskingDisconnect, titleVisibility: .visible) {
                Button("끊고 서버의 사본 지우기", role: .destructive) {
                    Task { await service.disconnect(erasing: true) }
                }
                Button("끊기만 하기") {
                    Task { await service.disconnect(erasing: false) }
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text("앱의 일정은 그대로 남습니다.")
            }
        }
    }

    @ViewBuilder
    private var failureText: some View {
        if let failure = service.failure {
            Text(failure.koreanText)
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}
