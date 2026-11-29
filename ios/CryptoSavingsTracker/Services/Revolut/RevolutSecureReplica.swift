#if REVOLUT_SANDBOX
import CryptoKit
import Foundation
import Security

nonisolated struct RevolutQueuedCommand: Codable, Sendable {
    let operationID: UUID
    let op: String
    let assetID: UUID?
    let payload: Data
    var prepared: RevolutWireResult?
}

nonisolated struct RevolutReplica: Codable, Sendable {
    var assets: [String: RevolutWireAsset] = [:]
    var queue: [RevolutQueuedCommand] = []
    var receipts: [String: Int] = [:]
    var confirmedCursor = 0
    var pendingMirror: Set<UUID> = []
    var lastRole: String?
    var lastEpoch: Int?
    var localDisconnections: [String: Int]?

    func supersededHoldings(latest: UUID?, online: Set<UUID>) -> Set<UUID> {
        let privateData = assets.values.filter { $0.projection != nil || $0.staleBalance != nil }.map(\.assetID)
        let prepared = queue.filter { $0.prepared != nil }.compactMap(\.assetID)
        return Set(privateData + prepared).union(online).filter { $0 != latest }
    }

    mutating func discardFunding(for ids: Set<UUID>) {
        for id in ids { assets[id.revolutKey]?.suppress(preserveDated: false) }
        queue.removeAll { $0.prepared != nil && $0.assetID.map(ids.contains) == true }
    }

    mutating func enqueue(_ command: RevolutCommand) throws -> RevolutQueuedCommand {
        guard let id = command.operationID else { throw RevolutClientError.invalidResponse }
        let body = try RevolutTransport.encode(command)
        if let old = queue.first(where: { $0.operationID == id }) {
            guard old.payload == body else { throw RevolutClientError.outdated }
            return old
        }
        let item = RevolutQueuedCommand(operationID: id, op: command.op, assetID: command.assetID, payload: body)
        queue.append(item)
        return item
    }
}

nonisolated enum RevolutSecureStorage {
    private static var acceptanceSuffix: String {
        let info = ProcessInfo.processInfo
        guard info.arguments.contains("UITEST_SEED_REVOLUT"), let supplied = info.environment["CST_REVOLUT_RUN_ID"],
              let run = UUID(uuidString: supplied) else { return "" }
        return "." + run.revolutKey
    }

    private static var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "xax.RevolutSandbox.pair.v1" + acceptanceSuffix,
         kSecAttrAccount as String: "owner-service", kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    static func credential() throws -> RevolutCredential? {
        var query = keyQuery
        query[kSecReturnData as String] = true
        var raw: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &raw)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = raw as? Data else { throw RevolutClientError.storage }
        return try JSONDecoder().decode(RevolutCredential.self, from: data)
    }

    static func store(_ credential: RevolutCredential) throws {
        var query = keyQuery
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = try RevolutTransport.encode(credential)
        // Pairing never overwrites an existing device's key or a pending outbox.
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw RevolutClientError.storage }
    }

    private static func cacheFile() throws -> URL {
        let fm = FileManager.default
        var dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("RevolutSandboxPrivate" + acceptanceSuffix, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try dir.setResourceValues(attributes)
        return dir.appendingPathComponent("replica-v1")
    }

    static func read(for credential: RevolutCredential, from location: URL? = nil) throws -> RevolutReplica {
        let file = try location ?? cacheFile()
        guard FileManager.default.fileExists(atPath: file.path) else { return RevolutReplica() }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let data = try AES.GCM.open(box, using: SymmetricKey(data: credential.cacheKey),
                                    authenticating: Data(credential.deviceID.utf8))
        return try JSONDecoder().decode(RevolutReplica.self, from: data)
    }

    static func write(_ replica: RevolutReplica, for credential: RevolutCredential, to location: URL? = nil) throws {
        let file = try location ?? cacheFile()
        let box = try AES.GCM.seal(RevolutTransport.encode(replica), using: SymmetricKey(data: credential.cacheKey),
                                   authenticating: Data(credential.deviceID.utf8))
        guard let encrypted = box.combined else { throw RevolutClientError.storage }
        #if os(iOS)
        try encrypted.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try encrypted.write(to: file, options: .atomic)
        #endif
    }

    static func forget() throws {
        let file = try cacheFile()
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        let status = SecItemDelete(keyQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RevolutClientError.storage }
    }
}
#endif
