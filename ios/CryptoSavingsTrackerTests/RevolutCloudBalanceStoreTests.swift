import CloudKit
import Foundation
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct RevolutCloudBalanceStoreTests {
    @Test("Only one initial source may update an asset across competing writes")
    func competingClaims() async throws {
        let backend = MemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let second = makeSnapshot(assetID: first.assetID, amount: 9_101)
        let store = backend.store

        backend.beforeSave = { try await store.claim(second, replacing: nil) }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.claim(first, replacing: nil)
        }
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("Handoff blocks stale device updates and stale disconnection")
    func handoffFencesOldDevice() async throws {
        let backend = MemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let second = makeSnapshot(assetID: first.assetID, amount: 9_101)
        let store = backend.store

        try await store.claim(first, replacing: nil)
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.claim(second, replacing: nil)
        }
        try await store.claim(second, replacing: first.generation)
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.publish(first)
        }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.release(assetID: first.assetID, sourceID: first.sourceID, generation: first.generation)
        }
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("A balance already in flight cannot win against a completed handoff")
    func inFlightPublishLosesToHandoff() async throws {
        let backend = MemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let second = makeSnapshot(assetID: first.assetID, amount: 9_101)
        let staleWriter = makeSnapshot(
            assetID: first.assetID, sourceID: first.sourceID, generation: first.generation,
            amount: 8_600, observationOffset: 1
        )
        let store = backend.store

        try await store.claim(first, replacing: nil)
        backend.beforeSave = { try await store.claim(second, replacing: first.generation) }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.publish(staleWriter)
        }
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("Disconnect removes the private balance and permits a later claim")
    func releaseKeepsTombstone() async throws {
        let backend = MemoryCloudDatabase()
        let first = makeSnapshot(amount: 0)
        let store = backend.store

        try await store.claim(first, replacing: nil)
        #expect(try await store.read(assetID: first.assetID)?.minorUnits == 0)
        try await store.release(assetID: first.assetID, sourceID: first.sourceID, generation: first.generation)
        #expect(try await store.read(assetID: first.assetID) == nil)
        let tombstone = try #require(backend.record)
        #expect(Set(tombstone.allKeys()) == ["state"])
        #expect(tombstone.encryptedValues.allKeys().isEmpty)

        let second = makeSnapshot(assetID: first.assetID, amount: -75)
        try await store.claim(second, replacing: nil)
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("An earlier or conflicting observation cannot replace the confirmed balance")
    func outOfOrderObservation() async throws {
        let backend = MemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let store = backend.store

        try await store.claim(first, replacing: nil)
        let earlier = makeSnapshot(
            assetID: first.assetID, sourceID: first.sourceID, generation: first.generation,
            amount: 1_000, observationOffset: -1
        )
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await store.publish(earlier) }
        let current = makeSnapshot(
            assetID: first.assetID, sourceID: first.sourceID, generation: first.generation,
            amount: -1, observationOffset: 1
        )
        try await store.publish(current)
        #expect(try await store.read(assetID: first.assetID) == current)
    }

    @Test("The private record contains only snapshot and device fields")
    func minimalCloudRecord() async throws {
        let backend = MemoryCloudDatabase()
        let snapshot = makeSnapshot(amount: 9_101)
        try await backend.store.claim(snapshot, replacing: nil)
        let record = try #require(backend.record)
        #expect(record.recordType == "RevolutBalanceSnapshot")
        #expect(record.parent == nil)
        #expect(record.share == nil)
        #expect(record.recordID.zoneID == CKRecordZone.default().zoneID)
        #expect(Set(record.allKeys()) == [
            "state", "sourceID", "sourceLabel", "generation", "currencyCode", "consentExpiresAt",
            "minorUnits", "observedAt"
        ])
        #expect(Set(record.encryptedValues.allKeys()) == ["minorUnits", "observedAt"])
        #expect(record["minorUnits"] == nil)
        #expect(record.encryptedValues["minorUnits"] as? Int64 == 9_101)
    }

    private func makeSnapshot(
        assetID: UUID = UUID(), sourceID: UUID = UUID(), generation: UUID = UUID(),
        amount: Int64, observationOffset: TimeInterval = 0
    ) -> RevolutCloudBalance {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        return RevolutCloudBalance(
            assetID: assetID, sourceID: sourceID, sourceLabel: "iPhone", generation: generation,
            minorUnits: amount, observedAt: now.addingTimeInterval(observationOffset),
            consentExpiresAt: now.addingTimeInterval(600)
        )
    }
}

@MainActor
private final class MemoryCloudDatabase {
    private(set) var record: CKRecord?
    private var version = 0
    private var fetchedVersions: [ObjectIdentifier: (record: CKRecord, version: Int)] = [:]
    var beforeSave: (() async throws -> Void)?

    var store: RevolutCloudBalanceStore {
        RevolutCloudBalanceStore(fetch: fetch, save: save)
    }

    private func fetch(_ id: CKRecord.ID) async throws -> CKRecord? {
        guard let record, record.recordID == id else { return nil }
        let copy = clone(record)
        fetchedVersions[ObjectIdentifier(copy)] = (copy, version)
        return copy
    }

    private func save(_ newRecord: CKRecord) async throws {
        let fetchedVersion = fetchedVersions.removeValue(forKey: ObjectIdentifier(newRecord))?.version
        if let beforeSave {
            self.beforeSave = nil
            try await beforeSave()
        }
        guard record == nil ? fetchedVersion == nil : fetchedVersion == version else {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue)
        }
        record = clone(newRecord)
        version += 1
    }

    private func clone(_ record: CKRecord) -> CKRecord {
        let copy = CKRecord(recordType: record.recordType, recordID: record.recordID)
        let encryptedKeys = Set(record.encryptedValues.allKeys())
        for key in record.allKeys() where !encryptedKeys.contains(key) {
            copy[key] = record[key]
        }
        for key in encryptedKeys {
            copy.encryptedValues[key] = record.encryptedValues[key]
        }
        return copy
    }
}
