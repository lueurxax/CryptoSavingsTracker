import CloudKit
import Foundation
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct RevolutCloudBalanceStoreTests {
    @Test("Only one initial source may update an asset across competing writes")
    func competingClaims() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let second = makeSnapshot(assetID: first.assetID, amount: 9_101)
        let store = backend.store

        backend.beforeSave = { try await store.claim(second, replacing: nil, owner: "owner") }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.claim(first, replacing: nil, owner: "owner")
        }
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("Handoff blocks stale device updates and stale disconnection")
    func handoffFencesOldDevice() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let second = makeSnapshot(assetID: first.assetID, amount: 9_101)
        let store = backend.store

        try await store.claim(first, replacing: nil, owner: "owner")
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.claim(second, replacing: nil, owner: "owner")
        }
        try await store.claim(second, replacing: first.generation, owner: "owner")
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.publish(first, owner: "owner")
        }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.release(assetID: first.assetID, sourceID: first.sourceID, generation: first.generation, owner: "owner")
        }
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("A balance already in flight cannot win against a completed handoff")
    func inFlightPublishLosesToHandoff() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let second = makeSnapshot(assetID: first.assetID, amount: 9_101)
        let staleWriter = makeSnapshot(
            assetID: first.assetID, sourceID: first.sourceID, generation: first.generation,
            amount: 8_600, observationOffset: 1
        )
        let store = backend.store

        try await store.claim(first, replacing: nil, owner: "owner")
        backend.beforeSave = { try await store.claim(second, replacing: first.generation, owner: "owner") }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.publish(staleWriter, owner: "owner")
        }
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("A synced GBP balance preserves its denomination through refresh and handoff")
    func currencyCannotChangeOnConnectedRecord() async throws {
        let store = RevolutMemoryCloudDatabase().store
        let original = makeSnapshot(currency: "GBP", amount: 65_237)
        try await store.claim(original, replacing: nil, owner: "owner")
        let mismatchedRefresh = makeSnapshot(assetID: original.assetID, sourceID: original.sourceID,
                                             generation: original.generation, currency: "JPY", amount: 652,
                                             observationOffset: 1)
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.publish(mismatchedRefresh, owner: "owner")
        }
        let mismatchedHandoff = makeSnapshot(assetID: original.assetID, currency: "EUR", amount: 65_237)
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.claim(mismatchedHandoff, replacing: original.generation, owner: "owner")
        }
        #expect(try await store.read(assetID: original.assetID) == original)
    }

    @Test("Disconnect removes the private balance and permits a later claim")
    func releaseKeepsTombstone() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let first = makeSnapshot(amount: 0)
        let store = backend.store

        try await store.claim(first, replacing: nil, owner: "owner")
        #expect(try await store.read(assetID: first.assetID)?.minorUnits == 0)
        try await store.release(assetID: first.assetID, sourceID: first.sourceID, generation: first.generation, owner: "owner")
        #expect(try await store.read(assetID: first.assetID) == nil)
        let tombstone = try #require(backend.record)
        #expect(Set(tombstone.allKeys()) == ["state", "generation"])
        #expect(tombstone.encryptedValues.allKeys().isEmpty)

        let second = makeSnapshot(assetID: first.assetID, amount: -75)
        let released = try await store.state(assetID: first.assetID)
        #expect(released.balance == nil)
        #expect(released.revision != first.generation)
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await store.claim(first, replacing: nil, owner: "owner")
        }
        try await store.claim(second, replacing: released.revision, owner: "owner")
        #expect(try await store.read(assetID: first.assetID) == second)
    }

    @Test("An earlier or conflicting observation cannot replace the confirmed balance")
    func outOfOrderObservation() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let first = makeSnapshot(amount: 8_500)
        let store = backend.store

        try await store.claim(first, replacing: nil, owner: "owner")
        let earlier = makeSnapshot(
            assetID: first.assetID, sourceID: first.sourceID, generation: first.generation,
            amount: 1_000, observationOffset: -1
        )
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await store.publish(earlier, owner: "owner") }
        let current = makeSnapshot(
            assetID: first.assetID, sourceID: first.sourceID, generation: first.generation,
            amount: -1, observationOffset: 1
        )
        try await store.publish(current, owner: "owner")
        #expect(try await store.read(assetID: first.assetID) == current)
    }

    @Test("The private record contains only snapshot and device fields")
    func minimalCloudRecord() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let snapshot = makeSnapshot(amount: 9_101)
        try await backend.store.claim(snapshot, replacing: nil, owner: "owner")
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

    @Test("Switching iCloud accounts invalidates source setup before a bank amount can be sent")
    func accountChangesDuringInitialClaim() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let snapshot = makeSnapshot(amount: 8_500)
        let store = backend.store
        backend.beforeSave = { backend.owner = "different" }
        await #expect(throws: RevolutCloudBalanceError.accountChanged) {
            try await store.claim(snapshot, replacing: nil, owner: "owner")
        }
        #expect(backend.record?.encryptedValues.allKeys().isEmpty == true)
        await #expect(throws: RevolutCloudBalanceError.accountChanged) {
            try await store.claim(snapshot, replacing: nil, owner: "owner")
        }
    }

    @Test("Switching accounts during record lookup cannot publish to a stranded matching source or falsely release it")
    func ownerChangesDuringPublishAndRelease() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let value = makeSnapshot(amount: 1_950)
        let marker = RevolutCloudBalance(assetID: value.assetID, sourceID: value.sourceID, sourceLabel: value.sourceLabel,
                                         generation: value.generation, currency: "EUR", minorUnits: nil, observedAt: nil,
                                         consentExpiresAt: value.consentExpiresAt)
        backend.owner = "other"
        try await backend.store.claim(marker, replacing: nil, owner: "other")
        backend.owner = "owner"
        try await backend.store.claim(value, replacing: nil, owner: "owner")
        backend.beforeFetch = { backend.owner = "other" }
        await #expect(throws: RevolutCloudBalanceError.accountChanged) {
            try await backend.store.publish(value, owner: "owner")
        }
        #expect(try await backend.store.read(assetID: value.assetID)?.minorUnits == nil)
        backend.owner = "owner"
        backend.beforeFetch = { backend.owner = "empty" }
        await #expect(throws: RevolutCloudBalanceError.accountChanged) {
            try await backend.store.release(assetID: value.assetID, sourceID: value.sourceID,
                                            generation: value.generation, owner: "owner")
        }
        backend.owner = "owner"
        #expect(try await backend.store.read(assetID: value.assetID) == value)
    }

    @Test("Competing 400 EUR edits against one 650 EUR observation cannot fund both goals")
    func competingAllocationCommits() async throws {
        let backend = RevolutMemoryCloudDatabase()
        var cash = makeSnapshot(amount: 65_000)
        cash.fundingQualified = true
        let observed = try #require(cash.observedAt)
        backend.date = observed
        try await backend.store.claim(cash, replacing: nil, owner: "owner")
        let first = UUID(), second = UUID()
        func commit(_ prior: [UUID: Int64], _ proposed: [UUID: Int64]) async throws {
            try await backend.store.commitAllocations(assetID: cash.assetID, owner: "owner", sourceID: cash.sourceID,
                                                      generation: cash.generation, observedAt: observed,
                                                      previous: prior, proposed: proposed)
        }
        backend.beforeSave = { try await commit([:], [second: 40_000]) }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) { try await commit([:], [first: 40_000]) }
        #expect(try await backend.store.read(assetID: cash.assetID)?.assignments == [second: 40_000])
        await #expect(throws: RevolutCloudBalanceError.allocationsChanged) { try await commit([:], [first: 40_000]) }
        try await commit([:], [second: 40_000, first: 0])
        await #expect(throws: RevolutCloudBalanceError.insufficientFunds) {
            try await commit([second: 40_000], [second: 40_000, first: 40_000])
        }
        await #expect(throws: RevolutCloudBalanceError.invalidRecord) {
            try await commit([second: 40_000], [first: .max, second: .max])
        }
        await #expect(throws: RevolutCloudBalanceError.invalidRecord) { try await commit([second: 40_000], [first: -1]) }
        let record = try #require(backend.record)
        #expect(record["assignments"] == nil)
        let encoded = try #require(record.encryptedValues["assignments"] as? Data)
        #expect(String(decoding: encoded, as: UTF8.self) == "{\"\(second.uuidString.lowercased())\":40000}")
    }

    @Test("The original writer cannot commit after handoff, after a superseding read, or at the freshness boundary")
    func requiresFreshSourceForAllocations() async throws {
        let backend = RevolutMemoryCloudDatabase()
        let clock = Date(timeIntervalSince1970: 1_750_000_000)
        backend.date = clock
        let first = RevolutCloudBalance(assetID: UUID(), sourceID: UUID(), sourceLabel: "Mac", generation: UUID(), currency: "EUR",
                                        minorUnits: 65_000, observedAt: clock, consentExpiresAt: clock.addingTimeInterval(7200),
                                        fundingQualified: true)
        let next = RevolutCloudBalance(assetID: first.assetID, sourceID: UUID(), sourceLabel: "iPhone", generation: UUID(), currency: "EUR",
                                       minorUnits: 65_000, observedAt: clock, consentExpiresAt: first.consentExpiresAt,
                                       fundingQualified: true)
        let split: [UUID: Int64] = [UUID(): 40_000]
        try await backend.store.claim(first, replacing: nil, owner: "owner")
        func commit(_ source: RevolutCloudBalance) async throws {
            try await backend.store.commitAllocations(assetID: source.assetID, owner: "owner", sourceID: source.sourceID,
                                                      generation: source.generation, observedAt: clock,
                                                      previous: [:], proposed: split)
        }
        backend.beforeSave = { try await backend.store.claim(next, replacing: first.generation, owner: "owner") }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) { try await commit(first) }
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) { try await commit(first) }
        #expect(try await backend.store.read(assetID: next.assetID)?.assignments == nil)
        backend.date = clock.addingTimeInterval(RevolutAssetBalances.freshness)
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await commit(next) }
        backend.date = clock.addingTimeInterval(-1)
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await commit(next) }
        backend.date = next.consentExpiresAt
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await commit(next) }
        backend.date = clock.addingTimeInterval(5)
        let refreshed = RevolutCloudBalance(assetID: next.assetID, sourceID: next.sourceID, sourceLabel: next.sourceLabel,
                                            generation: next.generation, currency: "EUR", minorUnits: 45_000, observedAt: backend.date,
                                            consentExpiresAt: next.consentExpiresAt, fundingQualified: true)
        try await backend.store.publish(refreshed, owner: "owner")
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await commit(next) }
        try await backend.store.disqualify(assetID: next.assetID, sourceID: next.sourceID, generation: next.generation, owner: "owner")
        await #expect(throws: RevolutCloudBalanceError.staleObservation) {
            try await backend.store.commitAllocations(assetID: next.assetID, owner: "owner", sourceID: next.sourceID,
                                                      generation: next.generation, observedAt: clock.addingTimeInterval(5),
                                                      previous: [:], proposed: split)
        }
    }

    @Test("Consent expiry, nonpositive balances and a lost acknowledgement cannot create extra designations")
    func allocationCapacityAndAmbiguousSave() async throws {
        let backend = RevolutMemoryCloudDatabase()
        var source = makeSnapshot(amount: 65_000)
        source.fundingQualified = true
        let observed = try #require(source.observedAt)
        backend.date = observed
        let split: [UUID: Int64] = [UUID(): 40_000]
        try await backend.store.claim(source, replacing: nil, owner: "owner")
        let store = backend.store
        func save(_ cash: RevolutCloudBalance, _ previous: [UUID: Int64], _ proposed: [UUID: Int64]) async throws {
            try await store.commitAllocations(assetID: cash.assetID, owner: "owner", sourceID: cash.sourceID,
                                              generation: cash.generation, observedAt: try #require(cash.observedAt),
                                              previous: previous, proposed: proposed)
        }
        backend.date = source.consentExpiresAt // Only ten minutes after observation, still inside freshness.
        await #expect(throws: RevolutCloudBalanceError.staleObservation) { try await save(source, [:], split) }
        backend.date = observed
        backend.deferNextWrite = true
        await #expect(throws: RevolutCloudBalanceError.unavailable) { try await save(source, [:], split) }
        let delivered = try #require(backend.delayedWrite)
        try delivered()
        try await save(source, [:], split)
        var stamp = observed
        for amount: Int64 in [0, -100] {
            stamp = stamp.addingTimeInterval(1)
            backend.date = stamp
            let empty = RevolutCloudBalance(assetID: source.assetID, sourceID: source.sourceID, sourceLabel: source.sourceLabel,
                                            generation: source.generation, currency: "EUR", minorUnits: amount, observedAt: stamp,
                                            consentExpiresAt: source.consentExpiresAt, fundingQualified: true)
            try await store.publish(empty, owner: "owner")
            await #expect(throws: RevolutCloudBalanceError.insufficientFunds) { try await save(empty, [:], split) }
            try await save(empty, amount == 0 ? split : [:], [:])
            #expect(try await store.read(assetID: source.assetID)?.assignments == [:])
        }
    }

    @Test("An explicit split survives a smaller balance and active handoff, but a new connection starts clean after release")
    func carriesExactAllocationsAcrossBalanceAndSourceChanges() async throws {
        let backend = RevolutMemoryCloudDatabase()
        var source = makeSnapshot(amount: 65_000)
        source.fundingQualified = true
        let first = UUID(), second = UUID()
        let split: [UUID: Int64] = [first: 40_000, second: 35_000]
        let at = try #require(source.observedAt)
        backend.date = at
        try await backend.store.claim(source, replacing: nil, owner: "owner")
        await #expect(throws: RevolutCloudBalanceError.allocationsChanged) {
            try await backend.store.commitAllocations(assetID: source.assetID, owner: "owner", sourceID: source.sourceID,
                                                      generation: source.generation, observedAt: at,
                                                      previous: split, proposed: [first: 20_000])
        }
        let seeded = RevolutMemoryCloudDatabase()
        seeded.date = at
        try await seeded.store.claim(source, replacing: nil, owner: "owner", initialAssignments: split)
        try await seeded.store.claim(source, replacing: nil, owner: "owner", initialAssignments: split)
        let smaller = RevolutCloudBalance(assetID: source.assetID, sourceID: source.sourceID, sourceLabel: source.sourceLabel,
                                          generation: source.generation, currency: "EUR", minorUnits: 45_000, observedAt: at.addingTimeInterval(1),
                                          consentExpiresAt: source.consentExpiresAt, fundingQualified: true)
        try await seeded.store.publish(smaller, owner: "owner")
        #expect(try await seeded.store.read(assetID: source.assetID)?.assignments == split)
        var handoff = makeSnapshot(assetID: source.assetID, amount: 65_000)
        handoff.fundingQualified = true
        await #expect(throws: RevolutCloudBalanceError.allocationsChanged) {
            try await seeded.store.claim(handoff, replacing: source.generation, owner: "owner", initialAssignments: [:])
        }
        try await seeded.store.claim(handoff, replacing: source.generation, owner: "owner")
        #expect(try await seeded.store.read(assetID: source.assetID)?.assignments == split)
        try await seeded.store.release(assetID: source.assetID, sourceID: handoff.sourceID, generation: handoff.generation, owner: "owner")
        let tombstone = try #require(seeded.record)
        #expect(tombstone.encryptedValues.allKeys().isEmpty)
        let previous = try await seeded.store.state(assetID: source.assetID)
        #expect(previous.balance == nil)
        var replacement = makeSnapshot(assetID: source.assetID, amount: 65_000)
        replacement.fundingQualified = true
        await #expect(throws: RevolutCloudBalanceError.sourceChanged) {
            try await seeded.store.claim(replacement, replacing: handoff.generation, owner: "owner", initialAssignments: [:])
        }
        try await seeded.store.claim(replacement, replacing: previous.revision, owner: "owner")
        #expect(try await seeded.store.read(assetID: source.assetID)?.assignments == nil)
    }

    @Test("Returning the allocations to their earlier amounts does not revalidate an open editor")
    func changeTagFencesABA() async throws {
        let backend = RevolutMemoryCloudDatabase()
        backend.emulateChangeTags = true
        let store = backend.store
        var source = makeSnapshot(amount: 65_000)
        source.fundingQualified = true
        let observed = try #require(source.observedAt)
        backend.date = observed
        try await store.claim(source, replacing: nil, owner: "owner", initialAssignments: [:])
        let old = try #require(try await store.read(assetID: source.assetID)?.changeTag)
        let first: [UUID: Int64] = [UUID(): 5_000]
        func edit(_ prior: [UUID: Int64], _ next: [UUID: Int64], _ tag: String?) async throws {
            try await store.commitAllocations(assetID: source.assetID, owner: "owner", sourceID: source.sourceID,
                                              generation: source.generation, observedAt: observed, previous: prior,
                                              proposed: next, expectedChangeTag: tag)
        }
        try await edit([:], first, old)
        try await edit([:], first, old) // Same result after a lost acknowledgement.
        let afterFirst = try #require(try await store.read(assetID: source.assetID)?.changeTag)
        try await edit(first, [:], afterFirst)
        await #expect(throws: RevolutCloudBalanceError.allocationsChanged) { try await edit([:], first, old) }
        await #expect(throws: RevolutCloudBalanceError.allocationsChanged) { try await edit([:], first, nil) }
        #expect(try await store.read(assetID: source.assetID)?.assignments == [:])
    }

    private func makeSnapshot(
        assetID: UUID = UUID(), sourceID: UUID = UUID(), generation: UUID = UUID(),
        currency: String = "EUR", amount: Int64, observationOffset: TimeInterval = 0
    ) -> RevolutCloudBalance {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        return RevolutCloudBalance(
            assetID: assetID, sourceID: sourceID, sourceLabel: "iPhone", generation: generation, currency: currency,
            minorUnits: amount, observedAt: now.addingTimeInterval(observationOffset),
            consentExpiresAt: now.addingTimeInterval(600)
        )
    }
}

@MainActor
final class RevolutMemoryCloudDatabase {
    var owner = "owner"
    var date = Date()
    var emulateChangeTags = false
    var available = true
    var record: CKRecord? { records[owner] }
    private var records: [String: CKRecord] = [:]
    private var versions: [String: Int] = [:]
    var beforeFetch: (() -> Void)?
    var deferNextWrite = false
    var delayedWrite: (() throws -> Void)?
    private var fetchedVersions: [ObjectIdentifier: (record: CKRecord, version: Int)] = [:]
    var beforeSave: (() async throws -> Void)?

    var store: RevolutCloudBalanceStore {
        RevolutCloudBalanceStore(fetch: fetch, save: save, accountID: { self.owner }, now: { self.date }, changeTag: { record in
            guard self.emulateChangeTags, let version = self.fetchedVersions[ObjectIdentifier(record)]?.version else { return nil }
            return String(version)
        })
    }

    private func fetch(_ id: CKRecord.ID) async throws -> CKRecord? {
        beforeFetch?()
        beforeFetch = nil
        guard available else { throw RevolutCloudBalanceError.unavailable }
        guard let record, record.recordID == id else { return nil }
        let copy = clone(record)
        fetchedVersions[ObjectIdentifier(copy)] = (copy, versions[owner, default: 0])
        return copy
    }

    private func save(_ newRecord: CKRecord) async throws {
        let fetchedVersion = fetchedVersions.removeValue(forKey: ObjectIdentifier(newRecord))?.version
        if let beforeSave {
            self.beforeSave = nil
            try await beforeSave()
        }
        let commit = {
            guard self.record == nil ? fetchedVersion == nil : fetchedVersion == self.versions[self.owner, default: 0] else {
                throw NSError(domain: CKErrorDomain, code: CKError.Code.serverRecordChanged.rawValue)
            }
            self.records[self.owner] = self.clone(newRecord)
            self.versions[self.owner, default: 0] += 1
        }
        if deferNextWrite {
            deferNextWrite = false
            delayedWrite = commit
            throw RevolutCloudBalanceError.unavailable
        }
        try commit()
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
