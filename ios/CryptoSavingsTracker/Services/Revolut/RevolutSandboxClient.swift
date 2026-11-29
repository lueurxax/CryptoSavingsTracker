#if REVOLUT_SANDBOX
import Combine
import CryptoKit
import Foundation
import SwiftData
import SwiftUI

@MainActor
final class RevolutSandboxClient: ObservableObject {
    static let shared = RevolutSandboxClient()

    @Published private(set) var role: String?
    @Published private(set) var epoch = 0
    @Published private(set) var enabled = false
    @Published private(set) var online = false
    @Published private(set) var pendingCleanups: [RevolutWireCleanup] = []
    @Published private(set) var pairedDevices: [RevolutWireDevice] = []
    @Published private(set) var replica = RevolutReplica()
    @Published private(set) var previews: [UUID: RevolutWireResult] = [:]
    @Published private(set) var message: String?

    private var credential: RevolutCredential?
    private var context: ModelContext?
    private var knownOnline = Set<UUID>()
    private var enrollmentCatalog: (assetIDs: Set<UUID>, goalIDs: Set<UUID>)?
    var disclosureEnrollment: (assetIDs: Set<UUID>, goalIDs: Set<UUID>)? {
        guard online, cacheHealthy, let catalog = enrollmentCatalog, replica.pendingMirror.isEmpty,
              !replica.queue.contains(where: { ["activate", "save", "confirm"].contains($0.op) }),
              let context, let markers = try? RevolutBoundary.markers(in: context),
              markers.allSatisfy({ row in
                  catalog.assetIDs.contains(row.assetID) && (row.goalID.map(catalog.goalIDs.contains) ?? true) &&
                  (replica.assets[row.assetID.revolutKey]?.splitRevision ?? -1) >= row.splitRevision
              }) else { return nil }
        return catalog
    }
    private var sequence = 0
    private var appliedSequence = 0
    private var monitor: Task<Void, Never>?
    private var lastFlagRevision: Int?
    private var recentlyRecoveredEpoch: Int?
    private var verifiedEpoch: Int?
    private var foreground = true
    private var inFlight = Set<UUID>()
    private var trustGeneration: UInt64 = 0
    private var cacheHealthy = true

    var isPaired: Bool { credential != nil }
    var deviceID: String? { credential?.deviceID }
    var confirmedCursor: Int { replica.confirmedCursor }
    var canWrite: Bool { cacheHealthy && online && role == "writer" && enabled && verifiedEpoch == epoch }

    private init() { loadStorage() }

    func sceneActive(_ active: Bool) {
        foreground = active
        trustGeneration &+= 1
        guard isPaired else { return }
        // A saved cache never establishes a new foreground session.
        sequence += 1; appliedSequence = sequence
        knownOnline.removeAll(); online = false; verifiedEpoch = nil
        RevolutBoundary.invalidateProjection(assetID: nil)
        if active { Task { await synchronize() } }
    }

    private func loadStorage() {
        do {
            credential = try RevolutSecureStorage.credential()
            guard let credential else { return }
            replica = try RevolutSecureStorage.read(for: credential)
            role = replica.lastRole; epoch = replica.lastEpoch ?? 0
            for item in replica.queue where item.op == "activate" {
                guard let assetID = item.assetID, let command = try? JSONDecoder().decode(RevolutCommand.self, from: item.payload) else { continue }
                let goals = (command.goals ?? [:]).keys.compactMap(UUID.init(uuidString:))
                RevolutBoundary.restorePendingActivation(assetID: assetID, goalIDs: Set(goals))
            }
            // A launch always needs a fresh authenticated state before presenting funding.
            for key in replica.assets.keys {
                let permit = (replica.assets[key]?.expiresAt ?? 0) > Date().timeIntervalSince1970
                replica.assets[key]?.suppress(preserveDated: permit)
            }
            try RevolutSecureStorage.write(replica, for: credential)
            cacheHealthy = true
        } catch { cacheHealthy = false; message = RevolutClientError.storage.localizedDescription }
    }

    func start(in context: ModelContext) async {
        self.context = context
        RevolutBoundary.ownerContext = context
        if !cacheHealthy { loadStorage() }
        guard isPaired, cacheHealthy else { return }
        if monitor == nil {
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled, let self else { break }
                    self.expire()
                    if self.foreground { await self.synchronize() }
                }
            }
        }
        await synchronize()
    }

    @discardableResult private func store<R>(_ change: (inout RevolutReplica) throws -> R) throws -> R {
        guard let credential, cacheHealthy else { throw RevolutClientError.storage }
        var next = replica
        let result = try change(&next)
        do { try RevolutSecureStorage.write(next, for: credential); replica = next; return result }
        catch {
            cacheHealthy = false
            knownOnline.removeAll()
            online = false
            RevolutBoundary.invalidateProjection(assetID: nil)
            throw RevolutClientError.storage
        }
    }

    func pair(address: String, fingerprint: String, code: String, context: ModelContext) async throws {
        guard !isPaired, cacheHealthy else { throw RevolutClientError.restricted }
        let endpoint = try RevolutEndpoint(address: address, fingerprint: fingerprint)
        struct Pair: Encodable { let code, deviceID: String }
        struct Paired: Decodable { let token, deviceID, role: String; let epoch: Int }
        let id = UUID().revolutKey
        let body = try RevolutTransport.encode(Pair(code: code.trimmingCharacters(in: .whitespacesAndNewlines), deviceID: id))
        let data = try await RevolutTransport.post(endpoint: endpoint, token: nil, path: "v1/pair", body: body)
        let result = try JSONDecoder().decode(Paired.self, from: data)
        guard result.deviceID.lowercased() == id, !result.token.isEmpty, ["writer","viewer"].contains(result.role) else {
            throw RevolutClientError.invalidResponse
        }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let fresh = RevolutCredential(token: result.token, deviceID: id, endpoint: endpoint, cacheKey: key)
        try RevolutSecureStorage.store(fresh)
        credential = fresh
        try store { $0 = RevolutReplica() }
        await start(in: context)
    }

    private func post(_ body: Data) async throws -> Data {
        guard let credential else { throw RevolutClientError.unpaired }
        do {
            let data = try await RevolutTransport.post(endpoint: credential.endpoint, token: credential.token,
                                                       path: "v1/command", body: body)
            guard self.credential?.deviceID == credential.deviceID else { throw RevolutClientError.unpaired }
            return data
        } catch let error as RevolutClientError {
            if case .code(let code) = error, ["unpaired", "device_revoked", "invalid_token", "unauthorized"].contains(code) {
                try forgetRevokedDevice()
            }
            throw error
        }
    }

    private func forgetRevokedDevice() throws {
        trustGeneration &+= 1
        monitor?.cancel(); monitor = nil
        online = false; enabled = false; role = nil; recentlyRecoveredEpoch = nil
        knownOnline.removeAll(); previews.removeAll()
        RevolutBoundary.invalidateProjection(assetID: nil)
        try RevolutSecureStorage.forget()
        credential = nil; replica = RevolutReplica(); pairedDevices = []; pendingCleanups = []
        message = "Device pairing has ended."
    }

    func synchronize(assetID: UUID? = nil) async {
        guard isPaired, cacheHealthy, foreground else { return }
        sequence += 1
        let order = sequence
        do {
            let bytes = try await post(RevolutTransport.encode(RevolutCommand(op: "state", assetID: assetID)))
            let state = try JSONDecoder().decode(RevolutWireState.self, from: bytes)
            guard order >= appliedSequence else { return }
            guard state.status == "state", ["writer","viewer"].contains(state.role),
                  state.epoch >= epoch, state.cursor >= replica.confirmedCursor,
                  state.role != "writer" || state.recoveryRequired || state.hasRecoveredWriter,
                  assetID == nil || state.asset == nil || state.asset?.assetID == assetID else {
                throw RevolutClientError.invalidResponse
            }
            let firstEnrollment = try state.historicalEnrollment(previouslyConfirmed: replica.goalFirstEnrollmentAt)
            if replica.goalFirstEnrollmentAt != firstEnrollment {
                try store { $0.goalFirstEnrollmentAt = firstEnrollment }
            }
            appliedSequence = order
            enrollmentCatalog = (Set(state.enrolledAssetIDs), Set(state.enrolledGoalIDs))
            pendingCleanups = state.pendingCleanups ?? []
            // Scope the projection even when the selected holding's next reading is booked-only.
            // A state request for a previously linked asset also reports the workspace selection.
            let superseded = replica.supersededHoldings(latest: state.latestAssetID, online: knownOnline)
            if !superseded.isEmpty {
                try store { $0.discardFunding(for: superseded) }
                knownOnline.subtract(superseded)
                for id in superseded { RevolutBoundary.invalidateProjection(assetID: id) }
            }
            if replica.lastRole != state.role || replica.lastEpoch != state.epoch {
                try store { $0.lastRole = state.role; $0.lastEpoch = state.epoch }
            }
            role = state.role; epoch = state.epoch; enabled = state.enabled; pairedDevices = state.pairedDevices
            if (!state.enabled && (knownOnline.count > 0 || !previews.isEmpty)) || (lastFlagRevision != nil && state.flagRevision != lastFlagRevision) {
                try clearCachedBalances()
            }
            lastFlagRevision = state.flagRevision
            if let asset = state.asset { try accept(asset, state: state) }
            else if let assetID { try suppress(assetID, dated: false) }
            online = true
            let checkpoint = replica.writerRecovery.flatMap { $0.epoch == state.epoch ? $0.cursor : nil }
            let unfinished = checkpoint.map { $0 < state.cursor } ?? false
            if state.recoveryRequired || unfinished || recentlyRecoveredEpoch != state.epoch {
                verifiedEpoch = nil
                var resume: Int?
                if state.recoveryRequired {
                    guard let acknowledged = state.recoveryAfterCursor, (0...state.cursor).contains(acknowledged) else {
                        throw RevolutClientError.invalidResponse
                    }
                    resume = min(checkpoint ?? 0, acknowledged)
                } else if unfinished { resume = checkpoint }
                try await recoverJournal(through: state.cursor, writerStart: resume,
                                         acknowledgmentRequired: state.recoveryRequired)
                guard order == appliedSequence, epoch == state.epoch else { return }
                recentlyRecoveredEpoch = state.epoch
                await synchronize(assetID: assetID)
                return
            }
            if replica.writerRecovery != nil { try store { $0.writerRecovery = nil } }
            if replica.confirmedCursor < state.cursor {
                try await recoverJournal(through: state.cursor)
                guard order == appliedSequence, epoch == state.epoch else { return }
            }
            verifiedEpoch = state.epoch
            message = nil
        } catch {
            guard order >= appliedSequence else { return }
            appliedSequence = order
            offline(error)
        }
    }

    private func accept(_ raw: RevolutWireAsset, state: RevolutWireState) throws {
        var asset = raw
        try asset.validate()
        let id = asset.assetID
        guard state.enrolledAssetIDs.contains(id) else { throw RevolutClientError.invalidResponse }
        if let old = replica.assets[id.revolutKey], old.bindingGeneration > asset.bindingGeneration ||
            old.sessionGeneration > asset.sessionGeneration || old.splitRevision > asset.splitRevision ||
            (old.bindingGeneration == asset.bindingGeneration &&
                (old.accessRevision > asset.accessRevision || old.snapshotRevision > asset.snapshotRevision)) {
            throw RevolutClientError.outdated
        }
        let pendingDisconnect = replica.queue.contains { item in
            guard item.assetID == id, ["disconnect","unlink"].contains(item.op),
                  let command = try? JSONDecoder().decode(RevolutCommand.self, from: item.payload) else { return false }
            return command.sessionGeneration == asset.sessionGeneration
        }
        let hasAccess = id == state.latestAssetID && state.enabled && !pendingDisconnect &&
            replica.localDisconnections?[id.revolutKey] != asset.sessionGeneration
        let isExpired = (asset.expiresAt ?? 0) <= Date().timeIntervalSince1970
        if !hasAccess || (isExpired && asset.projection != nil) {
            asset.suppress(preserveDated: false)
        }
        if !hasAccess || ["disconnected", "detached", "disabled", "renewalPending"].contains(asset.phase) {
            asset.suppress(preserveDated: false)
        }
        if let item = replica.queue.first(where: { $0.assetID == id && $0.prepared != nil }),
           let prepared = item.prepared, let command = try? JSONDecoder().decode(RevolutCommand.self, from: item.payload),
           (asset.projection == nil || state.role != "writer" || state.epoch != command.epoch ||
            command.splitRevision != asset.splitRevision ||
            prepared.snapshotRevision.map({ $0 != asset.snapshotRevision }) == true ||
            (prepared.expiresAt ?? 0) <= Date().timeIntervalSince1970) {
            try store { $0.queue.removeAll { $0.operationID == item.operationID } }
        }
        let old = replica.assets[id.revolutKey]
        if old != asset || replica.pendingMirror.contains(id) {
            try store { $0.assets[id.revolutKey] = asset; $0.pendingMirror.insert(id) }
            try mirror(asset, enrolledGoalIDs: state.enrolledGoalIDs)
        }
        if hasAccess { knownOnline.insert(id) } else { knownOnline.remove(id) }
        if let p = asset.projection, let expiry = asset.expiresAt {
            let funded = try unitMap(p.funded, currency: asset.currency)
            let assigned = try unitMap(asset.assignments, currency: asset.currency)
            RevolutBoundary.updateProjection(assetID: id, currency: asset.currency, splitRevision: asset.splitRevision,
                snapshotRevision: asset.snapshotRevision, expiresAt: Date(timeIntervalSince1970: expiry),
                balance: try p.balance.require(asset.currency, signed: true), free: try p.free.require(asset.currency),
                shortfall: try p.shortfall.require(asset.currency), funded: funded, assignments: assigned)
        } else { RevolutBoundary.invalidateProjection(assetID: id) }
    }

    private func unitMap(_ values: [String: RevolutWireMoney], currency: String) throws -> [UUID: Int64] {
        var result: [UUID: Int64] = [:]
        for (key, value) in values {
            guard let id = UUID(uuidString: key), result[id] == nil else { throw RevolutClientError.invalidResponse }
            result[id] = try value.require(currency)
        }
        return result
    }

    private func mirror(_ wire: RevolutWireAsset, enrolledGoalIDs: [UUID]) throws {
        guard let displayContext = context else { return }
        // Contacting the service from a form must never save that form's unconfirmed edits.
        let context = ModelContext(displayContext.container)
        context.autosaveEnabled = false
        let id = wire.assetID
        guard let asset = try context.fetch(FetchDescriptor<Asset>(predicate: #Predicate { $0.id == id })).first else { return }
        guard wire.currency == asset.currency, asset.revolutSplitRevision <= wire.splitRevision else {
            throw RevolutClientError.outdated
        }
        let amounts = try unitMap(wire.assignments, currency: wire.currency)
        let enrolled = Set(enrolledGoalIDs)
        let protectedGoals = Set((wire.reserveDetails ?? [:]).values.compactMap(\.goalID))
        let all = try context.fetch(FetchDescriptor<Goal>())
        let goals = all.filter { enrolled.contains($0.id) && $0.currency == wire.currency &&
            (amounts[$0.id] != nil || protectedGoals.contains($0.id) || $0.revolutEnrollmentAssetID == id) }
        try RevolutBoundary.applyEnrollment(asset: asset, goals: goals, currency: wire.currency,
                                              splitRevision: wire.splitRevision, assignments: amounts)
        for goal in goals { RevolutBoundary.mirrorAssignment(amounts[goal.id] ?? 0, asset: asset, goal: goal, in: context) }
        if context.hasChanges { try context.save() }
        if Set(goals.map(\.id)).isSuperset(of: Set(amounts.keys).union(protectedGoals)) { try store { $0.pendingMirror.remove(id) } }
    }

    func state(for asset: Asset) -> RevolutWireAsset? {
        guard let value = replica.assets[asset.id.revolutKey] else { return nil }
        let revision = asset.revolutSplitRevision
        var display = value.display(revision: revision, currency: asset.currency,
            canRead: online && knownOnline.contains(asset.id) && !replica.pendingMirror.contains(asset.id),
            now: Date().timeIntervalSince1970)
        if revision > value.splitRevision, let targets = try? RevolutBoundary.confirmedAssignments(for: asset) {
            display.splitRevision = revision
            display.assignments = targets
        }
        return display
    }

    func isEnrolled(_ asset: Asset) -> Bool {
        (!cacheHealthy && asset.isManualFiatCash && RevolutWireMoney.supports(asset.currency)) ||
            asset.revolutEnrollmentCurrency != nil || replica.assets[asset.id.revolutKey] != nil ||
            replica.queue.contains { $0.assetID == asset.id && $0.op == "activate" }
    }

    func pending(_ assetID: UUID) -> RevolutQueuedCommand? {
        replica.queue.first { $0.assetID == assetID && ["activate","save","confirm","disconnect","unlink","renew"].contains($0.op) }
    }

    private func suppress(_ assetID: UUID, dated: Bool) throws {
        knownOnline.remove(assetID)
        RevolutBoundary.invalidateProjection(assetID: assetID)
        guard replica.assets[assetID.revolutKey] != nil else { return }
        try store { data in
            data.assets[assetID.revolutKey]?.suppress(preserveDated: dated)
            if !dated { data.queue.removeAll { $0.assetID == assetID && $0.prepared != nil } }
        }
    }

    private func offline(_ error: Error) {
        trustGeneration &+= 1
        online = false
        knownOnline.removeAll()
        RevolutBoundary.invalidateProjection(assetID: nil)
        if isPaired, cacheHealthy {
            let now = Date().timeIntervalSince1970
            try? store { data in
                for id in data.assets.keys {
                    let permit = (data.assets[id]?.expiresAt ?? 0) > now
                    data.assets[id]?.suppress(preserveDated: permit)
                }
            }
        }
        message = error.localizedDescription
    }

    private func expire() {
        let now = Date().timeIntervalSince1970
        for asset in replica.assets.values where (asset.expiresAt ?? .greatestFiniteMagnitude) <= now {
            if asset.projection != nil || asset.staleBalance != nil { try? suppress(asset.assetID, dated: false) }
        }
        let expired = Set(replica.queue.compactMap { item in
            item.prepared.flatMap { ($0.expiresAt ?? 0) <= now ? item.operationID : nil }
        })
        if !expired.isEmpty { try? store { $0.queue.removeAll { expired.contains($0.operationID) } } }
        previews = previews.filter { ($0.value.expiresAt ?? 0) > now }
    }

    private func recoverJournal(through head: Int? = nil, writerStart: Int? = nil,
                                acknowledgmentRequired: Bool = false) async throws {
        let generation = trustGeneration, expectedEpoch = epoch
        var after = writerStart ?? replica.confirmedCursor
        var through = head
        repeat {
            try Task.checkCancellation()
            let command = RevolutCommand(op: "recover", epoch: expectedEpoch, throughCursor: through, afterCursor: after,
                                         pageSize: 128, receiptsOnly: true)
            let bytes = try await post(RevolutTransport.encode(command))
            let page = try JSONDecoder().decode(RevolutJournalPage.self, from: bytes)
            guard generation == trustGeneration, expectedEpoch == epoch, foreground else { throw RevolutClientError.outdated }
            try store { try $0.applyJournal(page, after: after, through: through, epoch: expectedEpoch,
                                            forWriterRecovery: writerStart != nil) }
            if !page.hasMore {
                if acknowledgmentRequired {
                    // Build the acknowledgment only from the replica that survived the atomic write above.
                    let ack = try replica.acknowledgeRecovery(epoch: expectedEpoch, through: page.throughCursor)
                    let bytes = try await post(RevolutTransport.encode(ack))
                    let result = try JSONDecoder().decode(RevolutWireResult.self, from: bytes)
                    guard generation == trustGeneration, expectedEpoch == epoch, foreground,
                          result.status == "recoveryAcknowledged", result.epoch == expectedEpoch,
                          result.cursor == page.throughCursor else { throw RevolutClientError.outdated }
                }
                return
            }
            through = page.throughCursor
            after = page.cursor
        } while true
    }

    func recover() async throws {
        try await recoverJournal()
        // Retry only previously persisted immutable commands. Never turn a prepared Save into an implicit Confirm.
        for queued in replica.queue where queued.prepared == nil && !inFlight.contains(queued.operationID) &&
            !["lifecycle","trackMonth","closeMonth"].contains(queued.op) {
            _ = try await deliver(queued)
        }
        await synchronize()
    }

    func clearCachedBalances() throws {
        previews.removeAll()
        knownOnline.removeAll()
        RevolutBoundary.invalidateProjection(assetID: nil)
        try store { data in
            for id in data.assets.keys { data.assets[id]?.suppress(preserveDated: false) }
            data.queue.removeAll { $0.prepared != nil }
        }
    }
}
#endif

#if REVOLUT_SANDBOX
extension RevolutSandboxClient {
    func reserveOpeningAsset(currency: String) async throws -> UUID {
        guard canWrite, RevolutWireMoney.supports(currency) else { throw RevolutClientError.restricted }
        let currentEpoch = epoch
        let operation = RevolutCommand(op: "reserveOpening", currency: currency, epoch: currentEpoch, operationID: UUID())
        let reply = try await submit(operation)
        guard canWrite, epoch == currentEpoch, reply.operationID == operation.operationID, let id = reply.assetID,
              reply.status == "reserved", reply.currency == currency else { throw RevolutClientError.outdated }
        return id
    }

    private func openingInventory(for assetID: UUID) async throws -> RevolutOpeningInventory {
        let read = RevolutCommand(op: "openingInventory", assetID: assetID, epoch: epoch)
        let bytes = try await post(RevolutTransport.encode(read))
        let inventory = try JSONDecoder().decode(RevolutOpeningInventory.self, from: bytes)
        guard inventory.assetID == assetID else { throw RevolutClientError.invalidResponse }
        return inventory
    }

    func restoreSampleOpenings(in context: ModelContext) async throws {
        guard canWrite, !context.hasChanges else { throw RevolutClientError.restricted }
        for currency in ["EUR", "GBP"] {
            let id = RevolutSandboxSeed.id(1, currency: currency)
            guard replica.assets[id.revolutKey] == nil else { continue }
            let source = try await openingInventory(for: id)
            guard source.status == "inventory", source.source == "sample", let revision = source.openingRevision
            else { throw RevolutClientError.openingPending }
            let expectedEpoch = epoch
            try await withAdmission {
                guard self.epoch == expectedEpoch else { throw RevolutClientError.outdated }
                var repair = RevolutCommand(op: "lifecycle", epoch: expectedEpoch, operationID: UUID())
                repair.action = "restoreOpening"
                repair.assetIDs = [id]
                repair.goalIDs = (source.assignments ?? [:]).keys.compactMap(UUID.init(uuidString:)).sorted { $0.revolutKey < $1.revolutKey }
                repair.openingRevision = revision
                try RevolutMutationAdmission.require(repair)
                try RevolutSandboxSeed.restore(source, currency: currency, in: context)
            }
        }
    }

    func preview(asset: Asset, renewing: Bool) async throws {
        guard canWrite, asset.isManualFiatCash, RevolutWireMoney.supports(asset.currency) else { throw RevolutClientError.restricted }
        if let queued = pending(asset.id), queued.op != "renew" { throw RevolutClientError.pending }
        var cmd = RevolutCommand(op: renewing ? "renew" : "preview", assetID: asset.id, currency: asset.currency,
                                 epoch: epoch, operationID: UUID())
        if renewing {
            guard let state = replica.assets[asset.id.revolutKey] else { throw RevolutClientError.outdated }
            cmd.sessionGeneration = state.sessionGeneration
            try suppress(asset.id, dated: false)
        }
        let result = try await submit(cmd)
        guard result.status == "preview", let options = result.choices, result.attemptID != nil else {
            throw RevolutClientError.invalidResponse
        }
        for item in options where item.balance != nil { _ = try item.balance?.require(item.currency, signed: true) }
        previews[asset.id] = result
    }

    func discardPreview(for assetID: UUID) { previews.removeValue(forKey: assetID) }

    func abandonPreview(assetID: UUID) async throws {
        guard let attempt = previews.removeValue(forKey: assetID)?.attemptID else { return }
        var cmd = RevolutCommand(op: "abandon", assetID: assetID, epoch: epoch, operationID: UUID())
        cmd.attemptID = attempt
        _ = try await submit(cmd)
    }

    func restoreAccess(assetID: UUID, reselect: Bool) async throws {
        guard let state = replica.assets[assetID.revolutKey], canWrite else { throw RevolutClientError.restricted }
        let cmd = RevolutCommand(op: reselect ? "reselect" : "restore", assetID: assetID, currency: state.currency,
            epoch: epoch, operationID: UUID(), sessionGeneration: state.sessionGeneration, accessRevision: state.accessRevision)
        _ = try await submit(cmd)
    }

    struct Opening {
        // Keep the clean read context and its model graph alive together through the local cutover guard.
        let context: ModelContext
        let asset: Asset
        var goals: [Goal]
        var assignments: [String: RevolutWireMoney]
        var roundings: [String]
    }

    func opening(for displayedAsset: Asset) throws -> Opening {
        guard let displayContext = displayedAsset.modelContext, !displayContext.hasChanges else { throw RevolutClientError.openingPending }
        let context = ModelContext(displayContext.container)
        context.autosaveEnabled = false
        let id = displayedAsset.id
        var query = FetchDescriptor<Asset>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 2
        let matches = try context.fetch(query)
        guard matches.count == 1, let asset = matches.first, asset.currency == displayedAsset.currency,
              asset.isManualFiatCash else { throw RevolutClientError.invalidImport }
        var result = Opening(context: context, asset: asset, goals: [], assignments: [:], roundings: [])
        var seen = Set<UUID>()
        for row in asset.allocations ?? [] {
            guard row.amountValue.isFinite, row.amountValue >= 0, let goal = row.goal,
                  seen.insert(goal.id).inserted else { throw RevolutClientError.invalidImport }
            guard row.amountValue > 0 else { continue }
            guard goal.lifecycleStatus == .active, goal.currency == asset.currency else { throw RevolutClientError.invalidImport }
            let amount = try RevolutWireMoney.fromLegacy(row.amountValue, currency: asset.currency)
            if (amount.units ?? 0) > 0 {
                result.goals.append(goal)
                result.assignments[goal.id.revolutKey] = amount
            }
            if Decimal(string: String(row.amountValue)) != Decimal(string: amount.entry) {
                result.roundings.append("\(goal.name): \(row.amountValue) → \(amount.label)")
            }
        }
        return result
    }

    func activate(asset: Asset, choice: RevolutWireChoice) async throws {
        guard canWrite, let preview = previews[asset.id], let attempt = preview.attemptID,
              (preview.expiresAt ?? 0) > Date().timeIntervalSince1970, choice.currency == asset.currency, choice.eligible,
              preview.choices?.contains(where: { $0.choiceID == choice.choiceID && $0.eligible }) == true,
              pending(asset.id) == nil else { throw RevolutClientError.restricted }
        let existing = replica.assets[asset.id.revolutKey]
        var cmd = RevolutCommand(op: "activate", assetID: asset.id, currency: asset.currency, epoch: epoch,
            operationID: UUID(), sessionGeneration: existing?.sessionGeneration, bindingGeneration: existing?.bindingGeneration,
            attemptID: attempt, choiceID: choice.choiceID)
        if existing == nil {
            let inventory = try await openingInventory(for: asset.id)
            guard canWrite, cmd.epoch == epoch, previews[asset.id]?.attemptID == attempt, pending(asset.id) == nil
            else { throw RevolutClientError.outdated }
            let opening = try opening(for: asset)
            cmd.openingRevision = try inventory.verify(assetID: asset.id, currency: asset.currency, assignments: opening.assignments)
            cmd.hasCashFlowClaims = false
            cmd.assignments = opening.assignments
            cmd.goals = Dictionary(uniqueKeysWithValues: opening.goals.map { ($0.id.revolutKey, $0.currency) })
            try RevolutBoundary.beginActivation(asset: opening.asset, goals: opening.goals)
        }
        let queued: RevolutQueuedCommand
        do { queued = try enqueue(cmd) }
        catch {
            RevolutBoundary.endActivation(assetID: asset.id)
            throw error
        }
        _ = try await deliver(queued)
        discardPreview(for: asset.id)
    }

    func refresh(assetID: UUID) async throws {
        guard let asset = replica.assets[assetID.revolutKey] else { throw RevolutClientError.restricted }
        do {
            _ = try await post(RevolutTransport.encode(RevolutCommand(op: "refresh", assetID: assetID,
                                                                      sessionGeneration: asset.sessionGeneration)))
            await synchronize(assetID: assetID)
        } catch {
            try? suppress(assetID, dated: true)
            await synchronize(assetID: assetID)
            throw error
        }
    }

    func save(asset: Asset, baseline: RevolutWireAsset, assignments: [String: RevolutWireMoney], goals: [Goal],
              allocateAll: UUID?) async throws -> RevolutWireResult {
        guard canWrite, let current = state(for: asset), current.projection != nil, pending(asset.id) == nil else {
            throw RevolutClientError.restricted
        }
        guard current.splitRevision == baseline.splitRevision, current.bindingGeneration == baseline.bindingGeneration,
              current.accessRevision == baseline.accessRevision, current.sessionGeneration == baseline.sessionGeneration else {
            throw RevolutClientError.outdated
        }
        var selected: [String: String] = [:]
        for goal in goals where assignments[goal.id.revolutKey] != nil {
            guard goal.currency == asset.currency, goal.lifecycleStatus == .active else { throw RevolutClientError.invalidImport }
            selected[goal.id.revolutKey] = goal.currency
        }
        let clean = try unitMap(assignments, currency: asset.currency)
        guard clean.keys.allSatisfy({ selected[$0.revolutKey] != nil || baseline.assignments[$0.revolutKey] != nil }) else {
            throw RevolutClientError.invalidImport
        }
        var cmd = RevolutCommand(op: "save", assetID: asset.id, currency: asset.currency, epoch: epoch, operationID: UUID(),
            sessionGeneration: baseline.sessionGeneration, bindingGeneration: baseline.bindingGeneration,
            accessRevision: baseline.accessRevision, splitRevision: baseline.splitRevision)
        cmd.assignments = assignments; cmd.goals = selected; cmd.allocateAllGoalID = allocateAll
        return try await submit(cmd)
    }

    func confirm(asset: Asset, prepared: RevolutQueuedCommand) async throws {
        guard canWrite, let result = prepared.prepared, let token = result.confirmationID,
              (result.expiresAt ?? 0) > Date().timeIntervalSince1970, state(for: asset)?.projection != nil,
              !replica.queue.contains(where: { $0.assetID == asset.id && $0.op == "confirm" }) else {
            throw RevolutClientError.restricted
        }
        var cmd = RevolutCommand(op: "confirm", assetID: asset.id, currency: asset.currency, epoch: epoch, operationID: UUID())
        cmd.confirmationID = token; cmd.saveOperationID = prepared.operationID.revolutKey
        _ = try await submit(cmd)
    }

    func discardPreparation(_ queued: RevolutQueuedCommand) throws {
        guard queued.prepared != nil, !inFlight.contains(queued.operationID),
              !replica.queue.contains(where: { $0.assetID == queued.assetID && $0.op == "confirm" }) else {
            throw RevolutClientError.pending
        }
        try store { $0.queue.removeAll { $0.operationID == queued.operationID } }
    }

    func endAccess(assetID: UUID, unlink: Bool) async throws {
        guard let state = replica.assets[assetID.revolutKey], role == "writer" || !online else {
            throw RevolutClientError.restricted
        }
        let op = unlink ? "unlink" : "disconnect"
        let old = replica.queue.first { item in
            guard item.op == op, item.assetID == assetID,
                  let cmd = try? JSONDecoder().decode(RevolutCommand.self, from: item.payload) else { return false }
            return cmd.sessionGeneration == state.sessionGeneration
        }
        let queued = try old ?? enqueue(RevolutCommand(op: op, assetID: assetID, epoch: epoch, operationID: UUID(),
                                                        sessionGeneration: state.sessionGeneration))
        try store { data in
            var blocked = data.localDisconnections ?? [:]
            blocked[assetID.revolutKey] = state.sessionGeneration
            data.localDisconnections = blocked
        }
        try suppress(assetID, dated: false)
        previews[assetID] = nil
        _ = try await deliver(queued)
    }

    func cleanup(assetID: UUID, generation: Int? = nil) async throws {
        guard let target = generation ?? replica.assets[assetID.revolutKey]?.sessionGeneration else {
            throw RevolutClientError.restricted
        }
        _ = try await post(RevolutTransport.encode(RevolutCommand(op: "cleanup", assetID: assetID,
                                                                   sessionGeneration: target)))
        await synchronize(assetID: assetID)
    }

    func handoff(to id: String) async throws {
        guard online, role == "writer", deviceID != id,
              pairedDevices.contains(where: { $0.deviceID == id && $0.role == "viewer" }) else { throw RevolutClientError.restricted }
        var cmd = RevolutCommand(op: "handoff", epoch: epoch, operationID: UUID())
        cmd.targetDeviceID = id
        _ = try await submit(cmd)
    }

    private func enqueue(_ command: RevolutCommand) throws -> RevolutQueuedCommand {
        guard isPaired else { throw RevolutClientError.unpaired }
        return try store { try $0.enqueue(command) }
    }

    private func submit(_ cmd: RevolutCommand) async throws -> RevolutWireResult {
        try await deliver(enqueue(cmd))
    }

    private func deliver(_ queued: RevolutQueuedCommand) async throws -> RevolutWireResult {
        guard inFlight.insert(queued.operationID).inserted else { throw RevolutClientError.pending }
        defer { inFlight.remove(queued.operationID) }
        let result: RevolutWireResult
        do {
            let bytes = try await post(queued.payload)
            result = try JSONDecoder().decode(RevolutWireResult.self, from: bytes)
            let command = try JSONDecoder().decode(RevolutCommand.self, from: queued.payload)
            switch (command.op, result.status) {
            case ("activate", "committed"), ("save", "committed"), ("confirm", "committed"),
                 ("save", "prepared"):
                guard result.assetID == command.assetID, let currency = command.currency, result.currency == currency,
                      let amounts = result.assignments else { throw RevolutClientError.invalidResponse }
                _ = try unitMap(amounts, currency: currency)
                if result.status == "committed" {
                    guard result.receiptID != nil, result.cursor != nil, result.splitRevision != nil else {
                        throw RevolutClientError.invalidResponse
                    }
                }
            case ("reserveOpening", "reserved"):
                guard result.operationID == command.operationID, result.assetID != nil, result.currency == command.currency
                else { throw RevolutClientError.invalidResponse }
            case ("preview", "preview"), ("renew", "preview"):
                guard let id = command.assetID, let choices = result.choices, result.attemptID != nil else {
                    throw RevolutClientError.invalidResponse
                }
                for choice in choices { _ = try choice.balance?.require(choice.currency, signed: true) }
                previews[id] = result
            case ("save", "invalidated"), ("preview", "expired"), ("renew", "expired"),
                 ("disconnect", "disconnected"), ("disconnect", "superseded"), ("unlink", "detached"),
                 ("unlink", "superseded"), ("reselect", "restored"), ("restore", "restored"),
                 ("abandon", "abandoned"), ("handoff", "committed"): break
            default: throw RevolutClientError.invalidResponse
            }
        } catch let error as RevolutClientError {
            if case .code(let code) = error, !["operation_pending", "service_unavailable", "internal_error"].contains(code),
               isPaired {
                try remove(queued)
                if queued.op == "activate", let id = queued.assetID { RevolutBoundary.endActivation(assetID: id) }
                await synchronize(assetID: queued.assetID)
            } else { offline(error) }
            throw error
        } catch {
            offline(error)
            throw error
        }
        if result.status == "prepared" {
            guard let cmd = try? JSONDecoder().decode(RevolutCommand.self, from: queued.payload),
                  let currency = cmd.currency, let proposed = result.assignments, result.confirmationID != nil,
                  result.expiresAt != nil, result.saveOperationID?.lowercased() == queued.operationID.revolutKey else {
                throw RevolutClientError.invalidResponse
            }
            _ = try unitMap(proposed, currency: currency)
            guard let free = result.free else { throw RevolutClientError.invalidResponse }
            _ = try free.require(currency)
            // A delayed G1 preparation must never appear on G2. A state read does not read the provider.
            await synchronize(assetID: queued.assetID)
            guard online, let id = queued.assetID, let current = replica.assets[id.revolutKey] else {
                throw RevolutClientError.unavailable
            }
            guard current.projection != nil, role == "writer", enabled, cmd.epoch == epoch,
                  cmd.bindingGeneration == current.bindingGeneration, cmd.sessionGeneration == current.sessionGeneration,
                  cmd.splitRevision == current.splitRevision, cmd.accessRevision == current.accessRevision,
                  result.snapshotRevision == current.snapshotRevision, result.flagRevision == lastFlagRevision,
                  (result.expiresAt ?? 0) > Date().timeIntervalSince1970 else {
                try remove(queued)
                throw RevolutClientError.outdated
            }
            try store { data in
                if let i = data.queue.firstIndex(where: { $0.operationID == queued.operationID }) { data.queue[i].prepared = result }
            }
        } else {
            // Keep an activation barrier in place until its confirmed marker is durable on this device.
            await synchronize(assetID: queued.assetID)
            if queued.op == "activate", let id = queued.assetID, (!online || replica.pendingMirror.contains(id) ||
                replica.assets[id.revolutKey] == nil) { throw RevolutClientError.pending }
            try remove(queued, result: result)
            if queued.op == "activate", let id = queued.assetID { RevolutBoundary.endActivation(assetID: id) }
        }
        return result
    }

    private func remove(_ item: RevolutQueuedCommand, result: RevolutWireResult? = nil) throws {
        let cmd = try JSONDecoder().decode(RevolutCommand.self, from: item.payload)
        try store { data in
            data.queue.removeAll { queued in queued.operationID == item.operationID ||
                (cmd.op == "confirm" && queued.operationID.revolutKey == cmd.saveOperationID?.lowercased()) }
            if let receipt = result?.receiptID, let cursor = result?.cursor { data.receipts[receipt] = cursor }
        }
    }

    func withAdmission<Value>(_ operation: () throws -> Value) async throws -> Value {
        let expectedDevice = credential?.deviceID
        let expectedEpoch = epoch
        let generation = trustGeneration
        var used = [RevolutQueuedCommand]()
        let value = try await RevolutMutationAdmission.perform(validate: {
            guard self.cacheHealthy, self.foreground, self.online, self.role == "writer",
                  self.verifiedEpoch == expectedEpoch, self.epoch == expectedEpoch,
                  self.trustGeneration == generation, let expectedDevice, self.credential?.deviceID == expectedDevice
            else { throw RevolutClientError.restricted }
        }, admit: { command in
            if let queued = try await self.admit(command) { used.append(queued) }
        }, operation: operation)
        if !used.isEmpty {
            let ids = Set(used.map(\.operationID))
            try store { $0.queue.removeAll { ids.contains($0.operationID) } }
        }
        return value
    }

    func trackMonth(assetID: UUID, month: String, timeZone: String, goalIDs: Set<UUID>, operationID: UUID = UUID()) throws {
        try RevolutMutationAdmission.require(.trackMonth(assetID: assetID, month: month, timeZone: timeZone,
                                                        goals: goalIDs, epoch: epoch, operationID: operationID))
    }

    func authorizeLifecycle(action: String, assetIDs: Set<UUID>, goalIDs: Set<UUID>, openingEdit: RevolutOpeningEdit? = nil) throws {
        var command = RevolutCommand(op: "lifecycle", epoch: epoch, operationID: UUID())
        command.action = action
        command.openingEdit = openingEdit
        command.assetIDs = assetIDs.sorted { $0.revolutKey < $1.revolutKey }
        command.goalIDs = goalIDs.sorted { $0.revolutKey < $1.revolutKey }
        try RevolutMutationAdmission.require(command)
    }

    func requireClosedPeriodUndo(_ history: RevolutClosedPeriodUndo) throws {
        var check = RevolutCommand(op: "verifyClosedPeriodUndo", epoch: epoch, throughCursor: confirmedCursor)
        check.closedPeriodUndo = history
        try RevolutMutationAdmission.require(check)
    }

    @discardableResult
    private func verifyCurrentWriter(for command: RevolutCommand) async throws -> RevolutWireState {
        let stateBytes = try await post(RevolutTransport.encode(RevolutCommand(op: "state")))
        let current = try JSONDecoder().decode(RevolutWireState.self, from: stateBytes)
        guard current.status == "state", current.hasRecoveredWriter, current.epoch == command.epoch,
              online, role == "writer", verifiedEpoch == command.epoch, foreground else {
            offline(RevolutClientError.restricted)
            throw RevolutClientError.restricted
        }
        if command.op == "lifecycle" {
            guard Set(current.enrolledAssetIDs).isDisjoint(with: command.assetIDs ?? []),
                  Set(current.enrolledGoalIDs).isDisjoint(with: command.goalIDs ?? []) else { throw RevolutBoundary.Error.unsupported }
        }
        return current
    }

    private func admit(_ command: RevolutCommand) async throws -> RevolutQueuedCommand? {
        if command.op == "verifyClosedPeriodUndo" {
            guard let history = command.closedPeriodUndo, let epoch = command.epoch, let cursor = command.throughCursor,
                  cursor >= 0, cursor == confirmedCursor, disclosureEnrollment != nil,
                  replica.queue.isEmpty, replica.pendingMirror.isEmpty else { throw RevolutBoundary.Error.incompleteHistory }
            try await history.authorize(epoch: epoch, throughCursor: cursor, previouslyConfirmed: replica.goalFirstEnrollmentAt,
                                       state: { try await self.verifyCurrentWriter(for: command) },
                                       read: { try await self.readMonth(assetID: $0, month: $1) })
            return nil
        }
        // A crash can leave an accepted absolute month selection in the queue after the local commit.
        // Recover that receipt before admitting the next transition for the same period.
        if let previous = try replica.precedingMonthTransition(for: command) {
            let original = try JSONDecoder().decode(RevolutCommand.self, from: previous.payload)
            _ = try await sendAdmission(original, queued: previous)
            try remove(previous)
        }
        let queued = try store { try $0.enqueueAdmission(command) }
        return try await sendAdmission(command, queued: queued)
    }

    private func sendAdmission(_ command: RevolutCommand, queued: RevolutQueuedCommand) async throws -> RevolutQueuedCommand {
        guard inFlight.insert(queued.operationID).inserted else { throw RevolutClientError.pending }
        defer { inFlight.remove(queued.operationID) }
        do {
            let response = try await post(queued.payload)
            let reply = try JSONDecoder().decode(RevolutWireResult.self, from: response)
            switch command.op {
            case "lifecycle":
                guard reply.status == "admitted", reply.operationID == queued.operationID, reply.receiptID != nil
                else { throw RevolutClientError.invalidResponse }
            case "trackMonth":
                guard reply.status == "tracked", reply.operationID == queued.operationID, reply.assetID == command.assetID,
                      reply.month == command.month, let selection = reply.goalIDs,
                      Set(selection) == Set(command.goalIDs ?? []) else { throw RevolutClientError.invalidResponse }
            default: throw RevolutClientError.restricted
            }
            // Receipt replay can be permitted to a former writer. A new local mutation
            // additionally needs the current, authenticated writer epoch.
            try await verifyCurrentWriter(for: command)
            return queued
        } catch {
            if case let RevolutClientError.code(code) = error,
               !["operation_pending", "service_unavailable"].contains(code), isPaired {
                try remove(queued)
            }
            if case RevolutClientError.unavailable = error { offline(error) }
            if case RevolutClientError.code("service_unavailable") = error { offline(error) }
            throw error
        }
    }

    func contributions(assetID: UUID, month: String, timeZone: String, goalIDs: Set<UUID>) async throws -> [UUID: Int64] {
        var cmd = RevolutCommand(op: "monthProgress", assetID: assetID)
        cmd.month = month; cmd.timeZone = timeZone; cmd.goalIDs = goalIDs.sorted { $0.revolutKey < $1.revolutKey }
        let result = try JSONDecoder().decode(RevolutWireMonth.self, from: await post(RevolutTransport.encode(cmd)))
        guard result.status == "progress", result.assetID == assetID, result.month == month, let currency = result.currency,
              currency == replica.assets[assetID.revolutKey]?.currency, let amounts = result.contributions else {
            throw RevolutClientError.invalidResponse
        }
        var output: [UUID: Int64] = [:]
        for (key, amount) in amounts {
            guard let id = UUID(uuidString: key), goalIDs.contains(id), output[id] == nil else { throw RevolutClientError.invalidResponse }
            output[id] = try amount.require(currency, signed: true)
        }
        return output
    }

    func readMonth(assetID: UUID, month: String) async throws -> RevolutWireMonth {
        var cmd = RevolutCommand(op: "month", assetID: assetID)
        cmd.month = month
        return try JSONDecoder().decode(RevolutWireMonth.self, from: await post(RevolutTransport.encode(cmd)))
    }

    func exportCSV() async throws -> URL {
        await synchronize()
        guard let context, disclosureEnrollment != nil else { throw RevolutClientError.unavailable }
        return try RevolutSandboxCSV.file(in: context)
    }

    func closeMonth(assetID: UUID, month: String, timeZone: String, throughCursor: Int,
                    goalIDs: Set<UUID>, operationID: UUID) async throws -> RevolutWireMonth {
        guard online, role == "writer" else { throw RevolutClientError.restricted }
        var cmd = RevolutCommand(op: "closeMonth", assetID: assetID, epoch: epoch, operationID: operationID)
        cmd.month = month; cmd.timeZone = timeZone; cmd.throughCursor = throughCursor
        cmd.goalIDs = goalIDs.sorted { $0.revolutKey < $1.revolutKey }
        let queued = try enqueue(cmd)
        let result = try JSONDecoder().decode(RevolutWireMonth.self, from: await post(queued.payload))
        if result.status == "closed" || result.status == "pending" { try remove(queued) }
        return result
    }
}
#endif
