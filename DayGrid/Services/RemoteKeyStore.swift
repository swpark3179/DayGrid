import Foundation
import Security

/// 중계 서버의 앱 키를 두는 곳. 앱은 Keychain, 테스트는 메모리를 쓴다.
@MainActor
struct RemoteKeyStore {
    var read: () -> String?
    /// `nil`이면 지운다. 저장했으면 `true`.
    var write: (String?) -> Bool

    /// 이 기기에만 둔다(iCloud 키체인과 백업으로 옮기지 않는다).
    /// 백그라운드 새로 고침에서도 읽도록, 재시동 뒤 한 번 잠금을 풀었으면 읽을 수 있게 한다.
    static let keychain: RemoteKeyStore = {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "io.github.swpark3179.DayGrid.remoteSync",
            kSecAttrAccount: "appKey",
        ]
        return RemoteKeyStore(
            read: {
                var result: CFTypeRef?
                let options: [CFString: Any] = [kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
                let status = SecItemCopyMatching(query.merging(options) { $1 } as CFDictionary, &result)
                guard status == errSecSuccess, let data = result as? Data else { return nil }
                return String(data: data, encoding: .utf8)
            },
            write: { key in
                let deleted = SecItemDelete(query as CFDictionary)
                guard let key else { return deleted == errSecSuccess || deleted == errSecItemNotFound }
                let values: [CFString: Any] = [
                    kSecValueData: Data(key.utf8),
                    kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                ]
                return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
            }
        )
    }()
}
