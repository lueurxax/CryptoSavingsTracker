import CloudKit
import Foundation

struct RevolutCloudBalance: Equatable, Sendable {
    static let currency = "EUR"

    let assetID: UUID
    let sourceID: UUID
    let sourceLabel: String
    let generation: UUID
    let minorUnits: Int64?
    let observedAt: Date?
    let consentExpiresAt: Date
}

enum RevolutCloudBalanceError: LocalizedError, Equatable, Sendable {
    case unavailable
    case invalidRecord
    case sourceChanged
    case staleObservation

    nonisolated var errorDescription: String? {
        switch self {
        case .unavailable: "The private iCloud balance is unavailable. Try again when iCloud is accessible."
        case .invalidRecord: "The synced Revolut balance could not be verified."
        case .sourceChanged: "The device that reads this Revolut balance changed. Reload the connection and try again."
        case .staleObservation: "A newer Revolut balance is already synced."
        }
    }
}

/// The default zone of the owner's private database stores one record per EUR asset. It has no sharing reference.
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
        static let currencyCode = "currencyCode"
        static let minorUnits = "minorUnits"
        static let observedAt = "observedAt"
        static let consentExpiresAt = "consentExpiresAt"
    }

    private let fetch: (CKRecord.ID) async throws -> CKRecord?
    private let save: (CKRecord) async throws -> Void

    init() {
        self.init(fetch: Self.fetchPrivateRecord, save: Self.savePrivateRecord)
    }

    init(fetch: @escaping (CKRecord.ID) async throws -> CKRecord?, save: @escaping (CKRecord) async throws -> Void) {
        self.fetch = fetch
        self.save = save
    }

    func read(assetID: UUID) async throws -> RevolutCloudBalance? {
        try snapshot(from: await loadRecord(assetID), assetID: assetID)
    }

    func claim(_ snapshot: RevolutCloudBalance, replacing generation: UUID?) async throws {
        try validate(snapshot)
        let record = try await loadRecord(snapshot.assetID)
        let current = try self.snapshot(from: record, assetID: snapshot.assetID)
        if current == snapshot { return }
        guard current?.generation == generation, snapshot.generation != current?.generation else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        // A fetched tombstone carries its server change tag so concurrent reclaims still use the same CAS.
        let updated = record ?? CKRecord(recordType: Self.recordType, recordID: Self.recordID(snapshot.assetID))
        write(snapshot, to: updated)
        try await saveRecord(updated)
    }

    func publish(_ snapshot: RevolutCloudBalance) async throws {
        try validate(snapshot)
        let record = try await loadRecord(snapshot.assetID)
        guard let record, let current = try self.snapshot(from: record, assetID: snapshot.assetID),
              current.sourceID == snapshot.sourceID, current.generation == snapshot.generation else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        if current == snapshot { return }
        guard snapshot.consentExpiresAt == current.consentExpiresAt, snapshot.sourceLabel == current.sourceLabel,
              let observedAt = snapshot.observedAt else {
            throw RevolutCloudBalanceError.invalidRecord
        }
        if let previous = current.observedAt, observedAt <= previous {
            throw RevolutCloudBalanceError.staleObservation
        }
        write(snapshot, to: record)
        try await saveRecord(record)
    }

    func release(assetID: UUID, sourceID: UUID, generation: UUID) async throws {
        let record = try await loadRecord(assetID)
        guard let record, let current = try snapshot(from: record, assetID: assetID) else { return }
        guard current.sourceID == sourceID, current.generation == generation else {
            throw RevolutCloudBalanceError.sourceChanged
        }
        record[Field.state] = Self.released as CKRecordValue
        record[Field.sourceID] = nil
        record[Field.sourceLabel] = nil
        record[Field.generation] = nil
        record[Field.currencyCode] = nil
        record[Field.consentExpiresAt] = nil
        record.encryptedValues[Field.minorUnits] = nil
        record.encryptedValues[Field.observedAt] = nil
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
        guard state == Self.connected, record[Field.currencyCode] as? String == RevolutCloudBalance.currency,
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
        let value = RevolutCloudBalance(
            assetID: assetID, sourceID: sourceID, sourceLabel: sourceLabel, generation: generation,
            minorUnits: amount, observedAt: observedAt, consentExpiresAt: expiresAt
        )
        try validate(value)
        return value
    }

    private func uuid(_ value: Any?) -> UUID? {
        guard let text = value as? String else { return nil }
        return UUID(uuidString: text)
    }

    private func validate(_ snapshot: RevolutCloudBalance) throws {
        guard !snapshot.sourceLabel.isEmpty, snapshot.sourceLabel.utf8.count <= 48,
              snapshot.sourceLabel.rangeOfCharacter(from: .controlCharacters) == nil,
              snapshot.consentExpiresAt.timeIntervalSinceReferenceDate.isFinite,
              (snapshot.minorUnits == nil) == (snapshot.observedAt == nil) else {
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
        record[Field.currencyCode] = RevolutCloudBalance.currency as CKRecordValue
        record[Field.consentExpiresAt] = snapshot.consentExpiresAt as CKRecordValue
        record.encryptedValues[Field.minorUnits] = snapshot.minorUnits.map { NSNumber(value: $0) }
        record.encryptedValues[Field.observedAt] = snapshot.observedAt as CKRecordValue?
    }

    private static func recordID(_ assetID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "revolut-balance-\(assetID.uuidString.lowercased())")
    }

    private static func fetchPrivateRecord(_ id: CKRecord.ID) async throws -> CKRecord? {
        guard !PersistenceRuntimeEnvironment.current().isTestRun else { throw RevolutCloudBalanceError.unavailable }
        return try await CKContainer.default().privateCloudDatabase.record(for: id)
    }

    private static func savePrivateRecord(_ record: CKRecord) async throws {
        guard !PersistenceRuntimeEnvironment.current().isTestRun else { throw RevolutCloudBalanceError.unavailable }
        let database = CKContainer.default().privateCloudDatabase
        let result = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
        )
        guard let saved = result.saveResults[record.recordID] else { throw RevolutCloudBalanceError.unavailable }
        _ = try saved.get()
    }
}
