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
    struct WriterRecovery: Codable, Sendable {
        let epoch, cursor: Int
        var token: String?
    }
    var assets: [String: RevolutWireAsset] = [:]
    var queue: [RevolutQueuedCommand] = []
    var receipts: [String: Int] = [:]
    var confirmedCursor = 0
    var writerRecovery: WriterRecovery?
    var pendingMirror: Set<UUID> = []
    var lastRole: String?
    var lastEpoch: Int?
    var localDisconnections: [String: Int]?
    var goalFirstEnrollmentAt: [String: TimeInterval]?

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

    mutating func enqueueAdmission(_ command: RevolutCommand) throws -> RevolutQueuedCommand {
        let intent = try RevolutMutationAdmission.intent(command)
        for item in queue where item.op == command.op {
            let cached = try JSONDecoder().decode(RevolutCommand.self, from: item.payload)
            if try RevolutMutationAdmission.intent(cached) == intent { return item }
            if command.op == "trackMonth", cached.assetID == command.assetID, cached.month == command.month,
               cached.epoch == command.epoch { throw RevolutClientError.pending }
        }
        return try enqueue(command)
    }

    func precedingMonthTransition(for command: RevolutCommand) throws -> RevolutQueuedCommand? {
        guard command.op == "trackMonth" else { return nil }
        let desired = try RevolutMutationAdmission.intent(command)
        for item in queue where item.op == "trackMonth" && item.assetID == command.assetID {
            let cached = try JSONDecoder().decode(RevolutCommand.self, from: item.payload)
            if cached.epoch == command.epoch, cached.month == command.month,
               try RevolutMutationAdmission.intent(cached) != desired { return item }
        }
        return nil
    }

    mutating func applyJournal(_ page: RevolutJournalPage, after: Int, through: Int?, epoch: Int,
                               forWriterRecovery: Bool = false) throws {
        guard page.status == "recovered", page.epoch == epoch,
              after >= 0, after <= confirmedCursor, after <= page.cursor, page.cursor <= page.throughCursor,
              through == nil || page.throughCursor == through,
              page.hasMore == (page.cursor < page.throughCursor), !page.hasMore || page.cursor > after,
              page.recoveryToken.map({ !$0.isEmpty && !page.hasMore }) ?? true,
              page.journal.count == page.cursor - after, page.journal.count <= 128 else {
            throw RevolutClientError.invalidResponse
        }
        var additions: [String: Int] = [:]
        for (offset, entry) in page.journal.enumerated() {
            let id = entry.receiptID.revolutKey
            guard entry.cursor == after + offset + 1, additions[id] == nil,
                  receipts[id].map({ $0 == entry.cursor }) ?? (entry.cursor > confirmedCursor) else {
                throw RevolutClientError.invalidResponse
            }
            additions[id] = entry.cursor
        }
        receipts.merge(additions) { original, _ in original }
        confirmedCursor = max(confirmedCursor, page.cursor)
        if forWriterRecovery { writerRecovery = .init(epoch: epoch, cursor: page.cursor, token: page.recoveryToken) }
    }

    func acknowledgeRecovery(epoch: Int, through head: Int) throws -> RevolutCommand {
        guard let checkpoint = writerRecovery, checkpoint.epoch == epoch, checkpoint.cursor == head,
              confirmedCursor >= head, let token = checkpoint.token else { throw RevolutClientError.outdated }
        return RevolutCommand(op: "acknowledgeRecovery", epoch: epoch, throughCursor: head, recoveryToken: token)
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
