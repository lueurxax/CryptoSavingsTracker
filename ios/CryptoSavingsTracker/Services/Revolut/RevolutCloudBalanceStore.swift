import CloudKit
import Foundation

struct RevolutCloudBalance: Equatable, Sendable {
    let assetID: UUID
    let sourceID: UUID
    let sourceLabel: String
    let generation: UUID
    let currency: String
    let minorUnits: Int64?
    let observedAt: Date?
    let consentExpiresAt: Date
    var fundingQualified = false
    var assignments: [UUID: Int64]?
    var changeTag: String?
}

enum RevolutCloudBalanceError: LocalizedError, Equatable, Sendable {
    case unavailable
    case invalidRecord
    case sourceChanged
    case staleObservation
    case accountChanged
    case allocationsChanged
    case insufficientFunds

    nonisolated var errorDescription: String? {
        switch self {
        case .unavailable: "The private iCloud balance is unavailable. Try again when iCloud is accessible."
        case .invalidRecord: "The synced Revolut balance could not be verified."
        case .sourceChanged: "The device that reads this Revolut balance changed. Reload the connection and try again."
        case .staleObservation: "A newer Revolut balance is already synced."
        case .accountChanged: "The iCloud account changed. Reconnect Revolut on the intended account."
        case .allocationsChanged: "The goal allocations changed. Reload them before saving."
        case .insufficientFunds: "The allocation total exceeds the available Revolut balance."
        }
    }
}

/// The owner's private database stores a single-currency balance and allocation split per asset.
@MainActor
struct RevolutCloudBalanceStore {
    private static let recordType = "RevolutBalanceSnapshot"
    private static let connected = "connected"
    private static let released = "released"

    private enum Field {
        static let state = "state"
        static let sourceID = "sourceID"
        static let sourceLabel = "sourceLabel"
        static let generation = "generation"
        static let claimRevision = "claimRevision"
        static let currencyCode = "currencyCode"
        static let minorUnits = "minorUnits"
        static let observedAt = "observedAt"
        static let consentExpiresAt = "consentExpiresAt"
        static let fundingQualified = "fundingQualified"
        static let assignments = "assignments"
    }

    private let fetch: (CKRecord.ID) async throws -> CKRecord?
    private let save: (CKRecord) async throws -> Void
    let accountID: () async throws -> String
    private let now: () -> Date
    private let changeTag: (CKRecord) -> String?

    init() {
        self.init(fetch: Self.fetchPrivateRecord, save: Self.savePrivateRecord, accountID: {
            guard !RevolutRuntime.isIsolated else { throw RevolutCloudBalanceError.unavailable }
            return try await CKContainer.default().userRecordID().recordName
        })
    }

    init(fetch: @escaping (CKRecord.ID) async throws -> CKRecord?, save: @escaping (CKRecord) async throws -> Void,
         accountID: @escaping () async throws -> String, now: @escaping () -> Date = { Date() },
         changeTag: @escaping (CKRecord) -> String? = { $0.recordChangeTag }) {
        self.fetch = fetch
        self.save = save
        self.accountID = accountID
        self.now = now
        self.changeTag = changeTag
    }

    func read(assetID: UUID) async throws -> RevolutCloudBalance? {
        try snapshot(from: await loadRecord(assetID), assetID: assetID)
    }

    func state(assetID: UUID) async throws -> (balance: RevolutCloudBalance?, revision: UUID?, owner: String) {
        let owner = try await accountID()
        let record = try await loadRecord(assetID)
        try await verifyAccount(owner)
        return (try snapshot(from: record, assetID: assetID), try claimRevision(of: record), owner)
    }

    private func verifyAccount(_ expected: String) async throws {
        guard try await accountID() == expected else { throw RevolutCloudBalanceError.accountChanged }
    }

    func claim(_ snapshot: RevolutCloudBalance, replacing generation: UUID?, owner: String,
               initialAssignments: [UUID: Int64]? = nil) async throws {
        try validate(snapshot)
        try await verifyAccount(owner)
        let record = try await loadRecord(snapshot.assetID)
        let current = try self.snapshot(from: record, assetID: snapshot.assetID)
        try await verifyAccount(owner)
        if current?.generation == snapshot.generation, current?.sourceID == snapshot.sourceID {
            try await publishObservation(snapshot, owner: owner, initialAssignments: initialAssignments)
            return
        }
        guard try claimRevision(of: record) == generation, snapshot.generation != current?.generation,
              current == nil || current?.currency == snapshot.currency else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        let updated = record ?? CKRecord(recordType: Self.recordType, recordID: Self.recordID(snapshot.assetID))
        if let initialAssignments {
            guard current == nil, snapshot.fundingQualified, snapshot.observedAt != nil else {
                throw RevolutCloudBalanceError.allocationsChanged
            }
            let seed = try checkedAssignments(initialAssignments)
            if record != nil {
                // Rebinding a released record explicitly confirms this split with the new account choice.
                updated.encryptedValues[Field.assignments] = try encodeAssignments(seed) as NSData
            }
        } else if current == nil {
            updated.encryptedValues[Field.assignments] = nil
        }
        // A fetched tombstone carries its server change tag so concurrent reclaims still use the same CAS.
        write(snapshot, to: updated)
        updated[Field.claimRevision] = nil
        if record == nil {
            // Establish a server change tag before sending a bank amount. An iCloud account switch
            // cannot turn the subsequent conditional publish into an initial write in another database.
            updated.encryptedValues[Field.minorUnits] = nil
            updated.encryptedValues[Field.observedAt] = nil
            updated[Field.fundingQualified] = nil
        }
        try await verifyAccount(owner)
        try await saveRecord(updated)
        if record == nil, snapshot.minorUnits != nil {
            try await verifyAccount(owner)
            try await publishObservation(snapshot, owner: owner, initialAssignments: initialAssignments)
        }
    }

    func publish(_ snapshot: RevolutCloudBalance, owner: String) async throws {
        try await publishObservation(snapshot, owner: owner, initialAssignments: nil)
    }

    private func publishObservation(_ snapshot: RevolutCloudBalance, owner: String,
                                    initialAssignments: [UUID: Int64]?) async throws {
        try await verifyAccount(owner)
        try validate(snapshot)
        let record = try await loadRecord(snapshot.assetID)
        try await verifyAccount(owner)
        guard let record, let current = try self.snapshot(from: record, assetID: snapshot.assetID),
              current.sourceID == snapshot.sourceID, current.generation == snapshot.generation,
              current.currency == snapshot.currency else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        var expected = snapshot
        expected.assignments = current.assignments
        expected.changeTag = current.changeTag
        if current == expected {
            if let initialAssignments, try checkedAssignments(initialAssignments) != current.assignments {
                throw RevolutCloudBalanceError.allocationsChanged
            }
            return
        }
        guard snapshot.consentExpiresAt <= current.consentExpiresAt, snapshot.sourceLabel == current.sourceLabel,
              let observedAt = snapshot.observedAt else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        if let previous = current.observedAt, observedAt <= previous {
            throw RevolutCloudBalanceError.staleObservation
        }
        if let initialAssignments {
            let seed = try checkedAssignments(initialAssignments)
            if current.assignments != seed {
                guard current.observedAt == nil, current.assignments == nil, snapshot.fundingQualified else {
                    throw RevolutCloudBalanceError.allocationsChanged
                }
                record.encryptedValues[Field.assignments] = try encodeAssignments(seed) as NSData
            }
        }
        write(snapshot, to: record)
        try await verifyAccount(owner)
        try await saveRecord(record)
    }

    func commitAllocations(assetID: UUID, owner: String, sourceID: UUID, generation: UUID, observedAt: Date,
                           previous: [UUID: Int64], proposed: [UUID: Int64], expectedChangeTag: String? = nil) async throws {
        try await verifyAccount(owner)
        let record = try await loadRecord(assetID)
        try await verifyAccount(owner)
        guard let record, let current = try snapshot(from: record, assetID: assetID),
              current.sourceID == sourceID, current.generation == generation else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        let date = now()
        guard current.fundingQualified, let capacity = current.minorUnits,
              current.observedAt == observedAt, date >= observedAt,
              date.timeIntervalSince(observedAt) < RevolutAssetBalances.allocationFreshness,
              date < current.consentExpiresAt else { throw RevolutCloudBalanceError.staleObservation }
        let next = try checkedAssignments(proposed, capacity: capacity)
        let prior = try checkedAssignments(previous)
        if current.assignments == next { return }
        guard current.changeTag == expectedChangeTag, (current.assignments ?? [:]) == prior else {
            throw RevolutCloudBalanceError.allocationsChanged
        }
        record.encryptedValues[Field.assignments] = try encodeAssignments(next) as NSData
        try await saveRecord(record)
    }

    private func checkedAssignments(_ values: [UUID: Int64], capacity: Int64? = nil) throws -> [UUID: Int64] {
        var total: Int64 = 0
        for value in values.values {
            let sum = total.addingReportingOverflow(value)
            guard value >= 0, !sum.overflow else { throw RevolutCloudBalanceError.invalidRecord }
            total = sum.partialValue
        }
        if let capacity, total > max(0, capacity) { throw RevolutCloudBalanceError.insufficientFunds }
        return values.filter { $0.value > 0 }
    }

    private func encodeAssignments(_ values: [UUID: Int64]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(Dictionary(uniqueKeysWithValues: values.map { ($0.key.uuidString.lowercased(), $0.value) }))
    }

    private func assignments(from record: CKRecord) throws -> [UUID: Int64]? {
        guard let stored = record.encryptedValues[Field.assignments] else { return nil }
        guard let data = stored as? Data, let raw = try? JSONDecoder().decode([String: Int64].self, from: data) else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        var result: [UUID: Int64] = [:]
        for (key, amount) in raw {
            guard let id = UUID(uuidString: key), id.uuidString.lowercased() == key, amount > 0 else {
                throw RevolutCloudBalanceError.invalidRecord
            }
            result[id] = amount
        }
        guard try encodeAssignments(result) == data else { throw RevolutCloudBalanceError.invalidRecord }
        return try checkedAssignments(result)
    }

    func disqualify(assetID: UUID, sourceID: UUID, generation: UUID, owner: String) async throws {
        try await verifyAccount(owner)
        let record = try await loadRecord(assetID)
        try await verifyAccount(owner)
        guard let record, let current = try snapshot(from: record, assetID: assetID),
              current.generation == generation, current.sourceID == sourceID else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        guard current.fundingQualified else { return }
        record[Field.fundingQualified] = nil
        try await saveRecord(record)
    }

    func release(assetID: UUID, sourceID: UUID, generation: UUID, owner: String) async throws {
        try await verifyAccount(owner)
        let record = try await loadRecord(assetID)
        try await verifyAccount(owner)
        guard let record, let current = try snapshot(from: record, assetID: assetID) else { return }
        guard current.sourceID == sourceID, current.generation == generation else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        try await releaseRecord(record)
    }

    /// Fence a claim whose write might still be reaching the server after the app lost its response.
    func cancelClaim(assetID: UUID, sourceID: UUID?, generation: UUID, predecessor: UUID?, owner: String) async throws {
        try await verifyAccount(owner)
        let record = try await loadRecord(assetID)
        let current = try snapshot(from: record, assetID: assetID)
        try await verifyAccount(owner)
        if let record, let current, current.sourceID == sourceID, current.generation == generation {
            try await releaseRecord(record)
        } else if try claimRevision(of: record) == predecessor {
            if let record, current != nil {
                // Preserve the incumbent source, amount and generation. Only pending replacement claims expire.
                record[Field.claimRevision] = UUID().uuidString as CKRecordValue
                try await saveRecord(record)
            } else {
                let tombstone = record ?? CKRecord(recordType: Self.recordType, recordID: Self.recordID(assetID))
                try await releaseRecord(tombstone)
            }
        }
    }

    private func claimRevision(of record: CKRecord?) throws -> UUID? {
        guard let record else { return nil }
        guard let revision = uuid(record[Field.claimRevision] ?? record[Field.generation]) else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        return revision
    }

    private func releaseRecord(_ record: CKRecord) async throws {
        record[Field.state] = Self.released as CKRecordValue
        record[Field.claimRevision] = nil
        record[Field.sourceID] = nil
        record[Field.sourceLabel] = nil
        // A delayed initial claim must not recreate a snapshot after another source has disconnected.
        record[Field.generation] = UUID().uuidString as CKRecordValue
        record[Field.currencyCode] = nil
        record[Field.consentExpiresAt] = nil
        record[Field.fundingQualified] = nil
        record.encryptedValues[Field.minorUnits] = nil
        record.encryptedValues[Field.observedAt] = nil
        // A later connection may select a different bank account for this asset.
        record.encryptedValues[Field.assignments] = nil
        try await saveRecord(record)
    }

    private func loadRecord(_ assetID: UUID) async throws -> CKRecord? {
        do {
            return try await fetch(Self.recordID(assetID))
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RevolutCloudBalanceError.unavailable
        }
    }

    private func saveRecord(_ record: CKRecord) async throws {
        do {
            try await save(record)
        } catch let error as CKError where error.code == .serverRecordChanged {
            throw RevolutCloudBalanceError.sourceChanged
        } catch let error as CKError where error.code == .partialFailure
            && (error.partialErrorsByItemID?[record.recordID] as? CKError)?.code == .serverRecordChanged {
            throw RevolutCloudBalanceError.sourceChanged
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RevolutCloudBalanceError.unavailable
        }
    }

    private func snapshot(from record: CKRecord?, assetID: UUID) throws -> RevolutCloudBalance? {
        guard let record else { return nil }
        guard record.recordType == Self.recordType, record.recordID == Self.recordID(assetID) else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        let state = record[Field.state] as? String
        if state == Self.released { return nil }
        guard state == Self.connected, let currency = record[Field.currencyCode] as? String,
              let sourceID = uuid(record[Field.sourceID]), let generation = uuid(record[Field.generation]),
              let sourceLabel = record[Field.sourceLabel] as? String, let expiresAt = record[Field.consentExpiresAt] as? Date else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        let rawAmount = record.encryptedValues[Field.minorUnits]
        let rawObservationDate = record.encryptedValues[Field.observedAt]
        let amount = rawAmount as? Int64
        let observedAt = rawObservationDate as? Date
        guard rawAmount == nil || amount != nil, rawObservationDate == nil || observedAt != nil else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        let funding = record[Field.fundingQualified] as? NSNumber
        let value = RevolutCloudBalance(
            assetID: assetID, sourceID: sourceID, sourceLabel: sourceLabel, generation: generation, currency: currency,
            minorUnits: amount, observedAt: observedAt, consentExpiresAt: expiresAt,
            fundingQualified: funding == NSNumber(value: Int64(1)), assignments: try assignments(from: record),
            changeTag: changeTag(record)
        )
        try validate(value)
        return value
    }

    private func uuid(_ value: Any?) -> UUID? {
        guard let text = value as? String else { return nil }
        return UUID(uuidString: text)
    }

    private func validate(_ snapshot: RevolutCloudBalance) throws {
        guard RevolutCurrency.holdings.contains(snapshot.currency),
              !snapshot.sourceLabel.isEmpty, snapshot.sourceLabel.utf8.count <= 48,
              snapshot.sourceLabel.rangeOfCharacter(from: .controlCharacters) == nil,
              snapshot.consentExpiresAt.timeIntervalSinceReferenceDate.isFinite,
              (snapshot.minorUnits == nil) == (snapshot.observedAt == nil),
              !snapshot.fundingQualified || snapshot.minorUnits != nil else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        if let observedAt = snapshot.observedAt, !(observedAt < snapshot.consentExpiresAt) {
            throw RevolutCloudBalanceError.invalidRecord
        }
    }

    private func write(_ snapshot: RevolutCloudBalance, to record: CKRecord) {
        record[Field.state] = Self.connected as CKRecordValue
        record[Field.sourceID] = snapshot.sourceID.uuidString as CKRecordValue
        record[Field.generation] = snapshot.generation.uuidString as CKRecordValue
        record[Field.sourceLabel] = snapshot.sourceLabel as CKRecordValue
        record[Field.currencyCode] = snapshot.currency as CKRecordValue
        record[Field.consentExpiresAt] = snapshot.consentExpiresAt as CKRecordValue
        record[Field.fundingQualified] = snapshot.fundingQualified ? NSNumber(value: Int64(1)) : nil
        record.encryptedValues[Field.minorUnits] = snapshot.minorUnits.map { NSNumber(value: $0) }
        record.encryptedValues[Field.observedAt] = snapshot.observedAt as CKRecordValue?
    }

    private static func recordID(_ assetID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "revolut-balance-\(assetID.uuidString.lowercased())")
    }

    private static func fetchPrivateRecord(_ id: CKRecord.ID) async throws -> CKRecord? {
        guard !RevolutRuntime.isIsolated else { throw RevolutCloudBalanceError.unavailable }
        return try await CKContainer.default().privateCloudDatabase.record(for: id)
    }

    private static func savePrivateRecord(_ record: CKRecord) async throws {
        guard !RevolutRuntime.isIsolated else { throw RevolutCloudBalanceError.unavailable }
        let database = CKContainer.default().privateCloudDatabase
        let result = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
        )
        guard let saved = result.saveResults[record.recordID] else { throw RevolutCloudBalanceError.unavailable }
        _ = try saved.get()
    }
}
