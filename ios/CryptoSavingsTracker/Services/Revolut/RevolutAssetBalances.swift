import CloudKit
import Foundation
import Observation
import os

/// A process-local projection of the signed-in owner's private bank snapshot.
nonisolated final class RevolutAssetBalances: Observable, @unchecked Sendable {
    @TaskLocal static var shared = RevolutAssetBalances()
    static let allocationFreshness: TimeInterval = 30 * 60
    private static let balanceFreshness: TimeInterval = 6 * 60 * 60

    private struct Entry: Sendable {
        let snapshot: RevolutCloudBalance
        let isSource: Bool
        let revision: UUID
    }

    private struct State: Sendable {
        var entries: [UUID: Entry] = [:]
        var requests: [UUID: UUID] = [:]
        var released: Set<UUID> = []
        var version: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let observation = ObservationRegistrar()
    private let read: @MainActor (UUID) async throws -> (snapshot: RevolutCloudBalance?, writer: Bool, released: Bool)
    typealias Commit = @MainActor (RevolutCloudBalance, [UUID: Int64], [UUID: Int64]) async throws -> Void
    private let commit: Commit
    private let refreshFromBank: @MainActor (UUID) async -> String?
    private let now: @Sendable () -> Date
    private var accountObserver: NSObjectProtocol?

    private convenience init() {
        #if DEBUG
        if UITestRevolutAllocationFixture.isEnabled {
            self.init(refreshFromBank: { UITestRevolutAllocationFixture.refreshFromBank($0) },
                      commit: { try UITestRevolutAllocationFixture.commit($0, $1, $2) },
                      read: { UITestRevolutAllocationFixture.read($0) })
            return
        }
        #endif
        self.init(refreshFromBank: { assetID in
            let flow = RevolutAssetBalanceFlow(assetID: assetID)
            flow.load()
            guard flow.isLoaded else { return flow.problem }
            await flow.reloadCloud()
            if flow.canReadBank { await flow.refresh() }
            return flow.problem
        }, commit: { snapshot, previous, proposed in
            let link = try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)
            let device = try RevolutLocalStore.load(UUID.self, for: .sourceDevice)
            guard let link, let owner = link.cloudOwner, !link.isDisconnecting,
                  link.owns(snapshot, deviceID: device), let date = snapshot.observedAt else {
                throw RevolutCloudBalanceError.sourceChanged
            }
            try await RevolutCloudBalanceStore().commitAllocations(
                assetID: snapshot.assetID, owner: owner, sourceID: snapshot.sourceID,
                generation: snapshot.generation, observedAt: date, previous: previous, proposed: proposed,
                expectedChangeTag: snapshot.changeTag
            )
        }, read: { id in
            let cloud = try await RevolutCloudBalanceStore().state(assetID: id)
            guard let balance = cloud.balance else { return (nil, false, cloud.revision != nil) }
            let link = try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)
            let source = try RevolutLocalStore.load(UUID.self, for: .sourceDevice)
            let writer = link?.cloudOwner == cloud.owner && link?.isDisconnecting == false
                && link?.owns(balance, deviceID: source) == true
            return (balance, writer, false)
        })
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) {
            [weak self] _ in self?.invalidate()
        }
    }

    init(now: @escaping @Sendable () -> Date = { Date() },
         refreshFromBank: @escaping @MainActor (UUID) async -> String? = { _ in nil },
         commit: @escaping Commit = { _, _, _ in throw RevolutCloudBalanceError.unavailable },
         read: @escaping @MainActor (UUID) async throws -> (RevolutCloudBalance?, Bool, Bool)) {
        self.now = now
        self.refreshFromBank = refreshFromBank
        self.commit = commit
        self.read = read
    }

    private var version: UInt64 {
        observation.access(self, keyPath: \.version)
        return state.withLock { $0.version }
    }

    @MainActor func reload(assetID: UUID) async {
        let request = UUID()
        state.withLock { $0.requests[assetID] = request }
        let result = try? await read(assetID)
        observation.withMutation(of: self, keyPath: \.version) {
            state.withLock { cache in
                guard cache.requests[assetID] == request else { return }
                cache.requests.removeValue(forKey: assetID)
                if result?.released == true { cache.released.insert(assetID) } else { cache.released.remove(assetID) }
                if let snapshot = result?.snapshot, snapshot.assetID == assetID, snapshot.fundingQualified,
                   snapshot.minorUnits != nil, snapshot.observedAt != nil {
                    let writer = result?.writer == true
                    let current = cache.entries[assetID]
                    let unchanged = current?.snapshot == snapshot && current?.isSource == writer
                    let revision = unchanged ? current?.revision ?? UUID() : UUID()
                    cache.entries[assetID] = Entry(snapshot: snapshot, isSource: writer, revision: revision)
                } else {
                    cache.entries.removeValue(forKey: assetID)
                }
                cache.version &+= 1
            }
        }
    }

    private func entry(for id: UUID, maximumAge: TimeInterval? = nil) -> Entry? {
        _ = version
        guard let entry = state.withLock({ $0.entries[id] }) else { return nil }
        if let maximumAge {
            let date = now()
            guard let time = entry.snapshot.observedAt, time <= date, date.timeIntervalSince(time) < maximumAge,
                  date < entry.snapshot.consentExpiresAt else { return nil }
        }
        return entry
    }

    private func snapshot(for assetID: UUID, currency: String, maximumAge: TimeInterval? = nil) -> RevolutCloudBalance? {
        guard let snapshot = entry(for: assetID, maximumAge: maximumAge)?.snapshot,
              snapshot.currency == currency.uppercased() else { return nil }
        return snapshot
    }

    func source(for assetID: UUID, currency: String) -> (isLocal: Bool, label: String)? {
        guard let entry = entry(for: assetID), entry.snapshot.currency == currency.uppercased() else { return nil }
        return (entry.isSource, entry.snapshot.sourceLabel)
    }

    @MainActor func refreshLinkedBalance(assetID: UUID) async -> String? {
        let problem = await refreshFromBank(assetID)
        await reload(assetID: assetID)
        return problem
    }

    /// An explicit planning refresh can read the bank on the device that owns the link.
    @MainActor func refreshStaleBalanceForPlanning(assetID: UUID, currency: String) async -> String? {
        await reload(assetID: assetID)
        guard minorUnits(for: assetID, currency: currency) == nil else { return nil }

        guard let source = source(for: assetID, currency: currency) else {
            return "Check the Revolut connection in Goals and refresh from the device connected to Revolut."
        }
        guard source.isLocal else {
            return "Refresh the Revolut balance in CryptoSavingsTracker on \(source.label), then tap Refresh here."
        }
        if let problem = await refreshLinkedBalance(assetID: assetID) { return problem }
        guard minorUnits(for: assetID, currency: currency) != nil else {
            return "A fresh Revolut balance is still unavailable. Check the Revolut connection in Goals."
        }
        return nil
    }

    func minorUnits(for assetID: UUID, currency: String) -> Int64? {
        snapshot(for: assetID, currency: currency, maximumAge: Self.balanceFreshness)?.minorUnits
    }

    func amount(for assetID: UUID, currency: String) -> Decimal? {
        guard let units = minorUnits(for: assetID, currency: currency) else { return nil }
        return RevolutCurrency.decimal(units, currency: currency.uppercased())
    }

    func lastAmount(for assetID: UUID, currency: String) -> Decimal? {
        guard let units = snapshot(for: assetID, currency: currency)?.minorUnits else { return nil }
        return RevolutCurrency.decimal(units, currency: currency.uppercased())
    }

    func observedAt(for assetID: UUID, currency: String) -> Date? {
        snapshot(for: assetID, currency: currency)?.observedAt
    }

    func assignments(for assetID: UUID, currency: String) -> [UUID: Int64]? {
        snapshot(for: assetID, currency: currency)?.assignments
    }

    @MainActor func commitAllocations(assetID: UUID, revision: UUID,
                                      previous: [UUID: Int64], proposed: [UUID: Int64]) async throws {
        guard let entry = entry(for: assetID, maximumAge: Self.allocationFreshness), entry.isSource, entry.revision == revision else {
            throw RevolutCloudBalanceError.staleObservation
        }
        let next = proposed.filter { $0.value != 0 }
        do {
            try await commit(entry.snapshot, previous, proposed)
        } catch {
            await reload(assetID: assetID)
            // A transport failure can follow a successful conditional server write.
            guard confirms(entry.snapshot, assignments: next) else { throw error }
            return
        }
        await reload(assetID: assetID)
        guard confirms(entry.snapshot, assignments: next) else {
            throw RevolutCloudBalanceError.allocationsChanged
        }
    }

    private func confirms(_ previous: RevolutCloudBalance, assignments: [UUID: Int64]) -> Bool {
        guard let current = entry(for: previous.assetID, maximumAge: Self.allocationFreshness), current.isSource else { return false }
        var expected = previous
        expected.assignments = assignments
        expected.changeTag = current.snapshot.changeTag
        return current.snapshot == expected
    }

    func confirmedDisconnected(assetID: UUID) -> Bool {
        _ = version
        return state.withLock { $0.released.contains(assetID) }
    }

    func allocationRevision(for assetID: UUID, currency: String) -> UUID? {
        guard let entry = entry(for: assetID, maximumAge: Self.allocationFreshness), entry.isSource,
              entry.snapshot.currency == currency.uppercased() else { return nil }
        return entry.revision
    }

    func forget(assetID: UUID) {
        observation.withMutation(of: self, keyPath: \.version) {
            state.withLock {
                $0.requests.removeValue(forKey: assetID)
                $0.entries.removeValue(forKey: assetID)
                $0.released.remove(assetID)
                $0.version &+= 1
            }
        }
    }

    private func invalidate() {
        observation.withMutation(of: self, keyPath: \.version) {
            state.withLock { $0 = State(version: $0.version &+ 1) }
        }
    }
}
