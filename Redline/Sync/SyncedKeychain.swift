import Foundation
import Security

/// The driver's own API keys (HERE, Mapbox) in the Keychain. Signed in to iCloud sync, they are saved as iCloud
/// Keychain items, which Apple syncs end to end encrypted to the driver's other iPhones. Never in a sync file.
enum SyncedKeychain {
    /// Signed in to sync, read straight from storage so any thread can ask.
    static var syncs: Bool { UserDefaults.standard.data(forKey: CloudSync.accountKey) != nil }

    /// Any Keychain error, such as -34018 on an unsigned simulator build, reads as no value.
    static func read(_ query: [String: Any]) -> String? {
        var request = query
        request[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Replaces the value; nil removes it (from every iPhone, when it was synced).
    @discardableResult
    static func save(_ value: String?, query: [String: Any], synced: Bool = SyncedKeychain.syncs) -> Bool {
        var match = query
        match[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        let removed = SecItemDelete(match as CFDictionary)
        guard let value else { return removed == errSecSuccess || removed == errSecItemNotFound }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrSynchronizable as String] = synced
        // A synced item cannot be limited to this device; both stay readable after first unlock for guidance.
        item[kSecAttrAccessible as String] = synced ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
