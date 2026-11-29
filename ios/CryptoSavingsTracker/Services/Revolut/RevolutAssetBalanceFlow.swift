import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

struct RevolutAssetLink: Codable {
    let assetID: UUID
    let appID: UUID
    let sessionID: UUID
    let expiresAt: Date
    let account: RevolutAccount
    let cloudGeneration: UUID?
    var cloudOwner: String?
    var previousCloudRevision: UUID?
    var claimPending: Bool?
    var initialAssignments: [UUID: Int64]?
    var disconnectState: DisconnectState?

    enum DisconnectState: String, Codable { case started, sessionClosed }
    var isDisconnecting: Bool { disconnectState != nil }

    init(assetID: UUID, appID: UUID, sessionID: UUID, expiresAt: Date, account: RevolutAccount,
         cloudGeneration: UUID? = nil) {
        self.assetID = assetID
        self.appID = appID
        self.sessionID = sessionID
        self.expiresAt = expiresAt
        self.account = account
        self.cloudGeneration = cloudGeneration
    }

    func owns(_ snapshot: RevolutCloudBalance?, deviceID: UUID?) -> Bool {
        guard let snapshot, let deviceID, let cloudGeneration else { return false }
        return snapshot.assetID == assetID && snapshot.sourceID == deviceID && snapshot.generation == cloudGeneration
            && snapshot.currency == account.currency
    }

    static func supports(currency: String, isManuallyTracked: Bool) -> Bool {
        isManuallyTracked && RevolutCurrency.holdings.contains(currency.uppercased())
    }
}

struct RevolutPendingSession: Codable {
    let assetID: UUID
    let appID: UUID
    let sessionID: UUID
}

/// All Apple app windows share one device Keychain connection. Hold its turn across provider and CloudKit awaits.
@MainActor
private enum RevolutDeviceOperations {
    static var active = false
    static var waiters: [CheckedContinuation<Void, Never>] = []
    static var unpersisted: [ObjectIdentifier: RevolutPendingSession] = [:]
    static weak var authorizing: RevolutAssetBalanceFlow?

    static func recoverReceipt(in store: any RevolutStoring.Type) -> RevolutPendingSession? {
        let key = ObjectIdentifier(store)
        guard let receipt = unpersisted[key] else { return nil }
        do {
            if let stored = try store.load(RevolutPendingSession.self, for: .pendingSession),
               stored.sessionID != receipt.sessionID { return receipt }
            try store.save(receipt, for: .pendingSession)
            unpersisted[key] = nil
        } catch {
            // Keep the known session in memory until Keychain unlocks.
        }
        return receipt
    }

    static func acquire() async {
        if active {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            active = true
        }
    }

    static func release() {
        if waiters.isEmpty { active = false } else { waiters.removeFirst().resume() }
    }
}

@MainActor
@Observable
final class RevolutAssetBalanceFlow {
    let assetID: UUID
    private let cloud: RevolutCloudBalanceStore?

    private(set) var hasLocalCredential = false
    private(set) var hasCredential = false
    private(set) var isLoaded = false
    private(set) var isBusy = false
    private(set) var problem: String?
    private(set) var link: RevolutAssetLink?
    private(set) var pending: RevolutAuthorization?
    private(set) var consent: RevolutConsent?
    private(set) var observation: RevolutObservation?
    private(set) var needsManualRevocation = false
    private(set) var cloudBalance: RevolutCloudBalance?
    private(set) var cloudReady = false
    private(set) var usingThisDevice = false
    private(set) var hasInterruptedConsent = false
    private var deviceID: UUID?
    private var currentOwner: String?
    private var expectedOwner: String?
    private var credentialOwner: String?
    private var cloudRevision: UUID?
    private var expectedSource: UUID?
    private var authorizedAppID: UUID?
    private var draftKeyID: UUID?
    var hasDraftKey: Bool { draftKeyID != nil }
    private var cleanupSessionID: UUID?
    private var observationGeneration = 0
    private var accountEpoch = 0

    private let store: any RevolutStoring.Type
    private let api: (RevolutCredential) -> RevolutAPI

    convenience init(assetID: UUID) {
        self.init(assetID: assetID, cloud: RevolutRuntime.isIsolated ? nil : RevolutCloudBalanceStore(),
                  store: RevolutLocalStore.self, api: RevolutAPI.init(credential:))
    }

    init(assetID: UUID, cloud: RevolutCloudBalanceStore?, store: any RevolutStoring.Type,
         api: @escaping (RevolutCredential) -> RevolutAPI) {
        self.assetID = assetID
        self.cloud = cloud
        self.store = store
        self.api = api
    }

    static func localManagementAssetID(store: any RevolutStoring.Type = RevolutLocalStore.self) throws -> UUID? {
        if let receipt = RevolutDeviceOperations.recoverReceipt(in: store) { return receipt.assetID }
        if let link = try store.load(RevolutAssetLink.self, for: .link) { return link.assetID }
        return try store.load(RevolutPendingSession.self, for: .pendingSession)?.assetID
    }

    static func canChangeCredential(in store: any RevolutStoring.Type) -> Bool {
        !RevolutDeviceOperations.active && RevolutDeviceOperations.authorizing == nil
            && RevolutDeviceOperations.unpersisted[ObjectIdentifier(store)] == nil
    }

    var localAssetLink: RevolutAssetLink? { link?.assetID == assetID ? link : nil }
    var canReadBank: Bool {
        guard let localAssetLink, !localAssetLink.isDisconnecting, localAssetLink.account.canBackAsset else { return false }
        if cloud != nil, localAssetLink.cloudOwner == nil || localAssetLink.cloudOwner != currentOwner { return false }
        return cloud == nil || (cloudReady && localAssetLink.owns(cloudBalance, deviceID: deviceID))
    }

    var canActivateLocalSource: Bool {
        guard let link = localAssetLink, cloudReady, let currentOwner, link.cloudOwner == currentOwner,
              link.claimPending == true, !link.isDisconnecting, link.account.canBackAsset else { return false }
        return cloudRevision == link.previousCloudRevision || link.owns(cloudBalance, deviceID: deviceID)
    }

    var deviceLabel: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    func load() {
        guard !isLoaded else { return }
        do {
            link = try store.load(RevolutAssetLink.self, for: .link)
            let credential = try store.load(RevolutCredential.self, for: .credential)
            credentialOwner = credential?.cloudOwner
            hasLocalCredential = credential != nil
            hasCredential = cloud == nil && hasLocalCredential
            deviceID = try store.load(UUID.self, for: .sourceDevice)
            if let receipt = try pendingReceipt() {
                if receipt.sessionID == link?.sessionID {
                    try clearReceipt(receipt.sessionID)
                } else {
                    cleanupSessionID = receipt.sessionID
                    hasInterruptedConsent = true
                }
            }
            needsManualRevocation = link?.isDisconnecting == true
            cloudReady = cloud == nil
            problem = nil
            isLoaded = true
        } catch {
            problem = "Revolut settings could not be read from Keychain."
        }
    }

    func reloadCloud() async {
        _ = RevolutDeviceOperations.recoverReceipt(in: store)
        guard let cloud else { return }
        await perform(readOnly: true) { try await readCloud(using: cloud) }
    }

    func chooseThisDevice() {
        guard cloudReady, !isBusy, !hasInterruptedConsent, link == nil || canActivateLocalSource else { return }
        expectedSource = cloudRevision
        expectedOwner = currentOwner
        usingThisDevice = true
        problem = nil
    }

    func importKey(from url: URL) {
        guard usingThisDevice, !isBusy, isLoaded, link == nil, pending == nil, consent == nil else { return }
        do {
            guard Self.canChangeCredential(in: store), try !store.exists(.credential) else { throw FlowError.existingLink }
            guard try store.load(RevolutAssetLink.self, for: .link) == nil, try pendingReceipt() == nil else {
                throw FlowError.existingLink
            }
            var credential = try RevolutCredential.importFile(url)
            credential.cloudOwner = expectedOwner
            credential.importID = UUID()
            try store.save(credential, for: .credential)
            draftKeyID = credential.importID
            credentialOwner = credential.cloudOwner
            hasLocalCredential = true
            hasCredential = true
            problem = nil
        } catch {
            problem = "Choose a valid Enable Banking PEM file with the application UUID as its filename."
        }
    }

    func discardDraftKey() throws {
        guard let draftKeyID else { return }
        if try store.load(RevolutCredential.self, for: .credential)?.importID == draftKeyID,
           Self.canChangeCredential(in: store), try !store.exists(.link), try !store.exists(.pendingSession) {
            try store.removeUnusedCredential()
            credentialOwner = nil
            hasLocalCredential = false
            hasCredential = false
        }
        self.draftKeyID = nil
    }

    func removeKey() {
        guard !isBusy, link == nil, pending == nil, consent == nil else { return }
        do {
            try store.removeUnusedCredential()
            draftKeyID = nil
            credentialOwner = nil
            hasLocalCredential = false
            hasCredential = false
            problem = nil
        } catch {
            problem = "The key could not be removed from Keychain."
        }
    }

    func begin() async {
        guard usingThisDevice, cloudReady, pending == nil, consent == nil else { return }
        let epoch = accountEpoch
        await perform {
            guard RevolutDeviceOperations.authorizing == nil, try store.load(RevolutAssetLink.self, for: .link) == nil,
                  try pendingReceipt() == nil else {
                throw FlowError.existingLink
            }
            if let cloud { try await verifyChosenSource(using: cloud) }
            let credential = try credential()
            guard credential.cloudOwner == expectedOwner else { throw FlowError.changedKey }
            let authorization = try await api(credential).beginAuthorization()
            guard epoch == accountEpoch else { throw RevolutCloudBalanceError.accountChanged }
            RevolutDeviceOperations.authorizing = self
            pending = authorization
            authorizedAppID = credential.appID
        }
    }

    func openFailed() {
        if RevolutDeviceOperations.authorizing === self { RevolutDeviceOperations.authorizing = nil }
        pending = nil
        authorizedAppID = nil
        problem = "The authorization window closed. Start a new connection to try again."
    }

    func authorize(with callback: URL, currency: String) async {
        guard let pending else { return }
        let epoch = accountEpoch
        await perform {
            guard epoch == accountEpoch, RevolutDeviceOperations.authorizing === self,
                  try store.load(RevolutAssetLink.self, for: .link) == nil,
                  try pendingReceipt() == nil else { throw FlowError.existingLink }
            self.pending = nil
            defer {
                if RevolutDeviceOperations.authorizing === self { RevolutDeviceOperations.authorizing = nil }
                if consent == nil { authorizedAppID = nil }
            }
            if let cloud { try await verifyChosenSource(using: cloud) }
            let credential = try authorizationCredential()
            let verified: RevolutConsent
            do {
                verified = try await api(credential).authorize(
                    callback: callback, pending: pending, currency: currency
                ) { sessionID in
                    let receipt = RevolutPendingSession(assetID: self.assetID, appID: credential.appID, sessionID: sessionID)
                    self.cleanupSessionID = sessionID
                    RevolutDeviceOperations.unpersisted[ObjectIdentifier(self.store)] = receipt
                    try self.persistPendingSession(receipt)
                }
            } catch {
                if let cleanupSessionID {
                    if error as? RevolutAPIError == .sessionCleanupUnconfirmed {
                        hasInterruptedConsent = true
                        needsManualRevocation = true
                        if let receipt = RevolutDeviceOperations.unpersisted[ObjectIdentifier(store)] {
                            try? persistPendingSession(receipt)
                            if RevolutDeviceOperations.unpersisted[ObjectIdentifier(store)] != nil {
                                throw FlowError.receiptNotSaved
                            }
                        }
                    } else {
                        // The API acknowledged deletion of the known session after failed validation.
                        try clearReceipt(cleanupSessionID)
                        self.cleanupSessionID = nil
                    }
                }
                throw error
            }
            guard epoch == accountEpoch else {
                hasInterruptedConsent = true
                throw RevolutCloudBalanceError.accountChanged
            }
            consent = verified
        }
    }

    func select(_ account: RevolutAccount, initialAssignments: [UUID: Int64]? = nil) async {
        guard usingThisDevice, let consent, consent.accounts.contains(account) else { return }
        let generation = observationGeneration
        let epoch = accountEpoch
        await perform {
            guard try pendingReceipt()?.sessionID == consent.id,
                  try store.load(RevolutAssetLink.self, for: .link) == nil else { throw FlowError.changedLink }
            if let cloud { try await verifyChosenSource(using: cloud) }
            let credential = try authorizationCredential()
            guard consent.expiresAt > Date() else { throw FlowError.expired }
            var candidate = RevolutAssetLink(
                assetID: assetID, appID: credential.appID, sessionID: consent.id,
                expiresAt: consent.expiresAt, account: account, cloudGeneration: cloud == nil ? nil : UUID()
            )
            candidate.cloudOwner = expectedOwner
            candidate.previousCloudRevision = expectedSource
            candidate.claimPending = cloud != nil
            if cloud != nil, cloudBalance == nil { candidate.initialAssignments = initialAssignments }
            let balance = try await api(credential).balance(
                for: candidate.account, sessionID: candidate.sessionID, currency: candidate.account.currency
            )
            guard candidate.expiresAt > Date() else { throw FlowError.expired }
            guard balance.fundingQualified else { throw RevolutAPIError.depositNotVerified }
            guard epoch == accountEpoch else { throw RevolutCloudBalanceError.accountChanged }
            guard try store.load(RevolutAssetLink.self, for: .link) == nil else {
                throw FlowError.existingLink
            }
            guard try self.credential().appID == candidate.appID else { throw FlowError.changedKey }
            guard try pendingReceipt()?.sessionID == consent.id else { throw FlowError.changedLink }
            try store.save(candidate, for: .link)
            link = candidate
            self.consent = nil
            authorizedAppID = nil
            usingThisDevice = false
            try clearReceipt(consent.id)
            cleanupSessionID = nil
            if let cloud { try await claim(candidate, balance: balance, using: cloud, visibility: generation) }
            if generation == observationGeneration { observation = balance }
        }
    }

    func activateLocalSource() async {
        guard usingThisDevice, let cloud, let link = localAssetLink, canActivateLocalSource else { return }
        let generation = observationGeneration
        await perform {
            try verifyStoredLink(link)
            try await verifyChosenSource(using: cloud)
            guard link.expiresAt > Date() else { throw FlowError.expired }
            let credential = try credential()
            guard credential.appID == link.appID else { throw FlowError.changedKey }
            let balance = try await api(credential).balance(
                for: link.account, sessionID: link.sessionID, currency: link.account.currency
            )
            guard balance.fundingQualified else { throw RevolutAPIError.depositNotVerified }
            guard link.expiresAt > Date() else { throw FlowError.expired }
            try verifyStoredLink(link)
            usingThisDevice = false
            try await claim(link, balance: balance, using: cloud, visibility: generation)
            if generation == observationGeneration { observation = balance }
        }
    }

    func refresh() async {
        guard let link, link.assetID == assetID, !link.isDisconnecting else { return }
        let generation = observationGeneration
        let epoch = accountEpoch
        await perform {
            observation = nil
            try verifyStoredLink(link)
            guard link.expiresAt > Date() else { throw FlowError.expired }
            if let cloud {
                try await readCloud(using: cloud)
                guard link.cloudOwner == currentOwner, link.owns(cloudBalance, deviceID: deviceID) else {
                    throw FlowError.notSource
                }
            }
            let credential = try credential()
            guard credential.appID == link.appID else { throw FlowError.changedKey }
            let balance: RevolutObservation
            do {
                balance = try await api(credential).balance(
                    for: link.account, sessionID: link.sessionID, currency: link.account.currency
                )
            } catch let error as RevolutAPIError {
                if [.depositNotVerified, .accountsNotVerified, .consentNotVerified, .availableBalanceNotVerified].contains(error),
                   let cloud, let deviceID, let generation = link.cloudGeneration, let owner = link.cloudOwner {
                    cloudBalance?.fundingQualified = false
                    try await cloud.disqualify(assetID: assetID, sourceID: deviceID, generation: generation, owner: owner)
                }
                throw error
            }
            guard link.expiresAt > Date() else { throw FlowError.expired }
            try verifyStoredLink(link)
            if let cloud {
                do {
                    guard epoch == accountEpoch else { throw RevolutCloudBalanceError.accountChanged }
                    let snapshot = try makeSnapshot(link, balance: balance)
                    guard let owner = link.cloudOwner else { throw RevolutCloudBalanceError.accountChanged }
                    try await cloud.publish(snapshot, owner: owner)
                    if generation == observationGeneration { cloudBalance = snapshot }
                } catch {
                    cloudReady = false
                    cloudBalance = nil
                    throw error
                }
            }
            if generation == observationGeneration { observation = balance }
        }
    }

    /// Cancel only the connection acquired by this editor, even if another window has since reconnected this asset.
    func discardClaim(_ draft: RevolutAssetLink) async -> Bool {
        func stillOwnsDraft() -> Bool {
            guard let link else { return false }
            return link.assetID == draft.assetID && link.sessionID == draft.sessionID && link.cloudGeneration == draft.cloudGeneration
        }
        if stillOwnsDraft() { await disconnect() }
        return !stillOwnsDraft()
    }

    func disconnect(onlyOnDevice: Bool = false) async {
        guard var link else { return }
        await perform {
            clearObservation()
            try verifyStoredLink(link)
            guard let current = try store.load(RevolutAssetLink.self, for: .link) else { throw FlowError.changedLink }
            link = current
            if !onlyOnDevice {
                if link.disconnectState == nil {
                    link.disconnectState = .started
                    try store.save(link, for: .link)
                    self.link = link
                }
                // Either service may be down. Always attempt both cleanups and keep the link for a retry.
                needsManualRevocation = true
                var bankCleanupFailed = false
                if link.disconnectState != .sessionClosed {
                    do {
                        try await closeSession(link.sessionID, appID: link.appID)
                        try verifyStoredLink(link)
                        var closed = link
                        closed.disconnectState = .sessionClosed
                        try store.save(closed, for: .link)
                        link = closed
                        self.link = closed
                    } catch {
                        bankCleanupFailed = true
                    }
                }
                do {
                    try await releaseSnapshot(for: link)
                } catch {
                    if bankCleanupFailed { throw RevolutAPIError.sessionCleanupUnconfirmed }
                    throw error
                }
                if bankCleanupFailed { throw RevolutAPIError.sessionCleanupUnconfirmed }
            }
            try verifyStoredLink(link)
            try store.remove(.link)
            self.link = nil
            needsManualRevocation = false
            usingThisDevice = false
        }
    }

    private func releaseSnapshot(for link: RevolutAssetLink) async throws {
        guard let cloud, let generation = link.cloudGeneration else { return }
        let deviceID = try store.load(UUID.self, for: .sourceDevice)
        if link.claimPending == true, let owner = link.cloudOwner {
            try await cloud.cancelClaim(assetID: link.assetID, sourceID: deviceID, generation: generation,
                                        predecessor: link.previousCloudRevision, owner: owner)
            if link.assetID == assetID { cloudBalance = nil }
            return
        }
        let state = try await cloud.state(assetID: link.assetID)
        if let owner = link.cloudOwner, state.owner != owner { throw RevolutCloudBalanceError.accountChanged }
        if link.owns(state.balance, deviceID: deviceID), let deviceID {
            try await cloud.release(assetID: link.assetID, sourceID: deviceID, generation: generation, owner: state.owner)
        }
        if link.assetID == assetID { cloudBalance = nil }
    }

    func abandon() async -> Bool {
        guard !isBusy else { return false }
        if RevolutDeviceOperations.authorizing === self { RevolutDeviceOperations.authorizing = nil }
        pending = nil
        guard hasInterruptedConsent || consent != nil else {
            authorizedAppID = nil
            return true
        }
        await perform {
            if let receipt = try pendingReceipt(), receipt.sessionID == cleanupSessionID {
                let active = try store.load(RevolutAssetLink.self, for: .link)
                if active?.sessionID != receipt.sessionID {
                    do {
                        try await closeSession(receipt.sessionID, appID: receipt.appID)
                    } catch {
                        needsManualRevocation = true
                        throw RevolutAPIError.sessionCleanupUnconfirmed
                    }
                }
                try clearReceipt(receipt.sessionID)
            }
            self.consent = nil
            cleanupSessionID = nil
            hasInterruptedConsent = false
            authorizedAppID = nil
            needsManualRevocation = false
        }
        return self.consent == nil && !hasInterruptedConsent
    }

    func forgetInterruptedConsent() {
        guard !isBusy, !RevolutDeviceOperations.active, needsManualRevocation, hasInterruptedConsent else { return }
        do {
            if let cleanupSessionID { try clearReceipt(cleanupSessionID) }
            cleanupSessionID = nil
            hasInterruptedConsent = false
            needsManualRevocation = false
            authorizedAppID = nil
            problem = nil
        } catch {
            problem = "The previous session could not be removed from Keychain."
        }
    }

    private func pendingReceipt() throws -> RevolutPendingSession? {
        if let receipt = RevolutDeviceOperations.recoverReceipt(in: store) { return receipt }
        return try store.load(RevolutPendingSession.self, for: .pendingSession)
    }

    private func clearReceipt(_ sessionID: UUID) throws {
        if try store.load(RevolutPendingSession.self, for: .pendingSession)?.sessionID == sessionID {
            try store.remove(.pendingSession)
        }
        if RevolutDeviceOperations.unpersisted[ObjectIdentifier(store)]?.sessionID == sessionID {
            RevolutDeviceOperations.unpersisted[ObjectIdentifier(store)] = nil
        }
    }

    private func persistPendingSession(_ receipt: RevolutPendingSession) throws {
        if let previous = try store.load(RevolutPendingSession.self, for: .pendingSession),
           previous.sessionID != receipt.sessionID { throw FlowError.existingLink }
        try store.save(receipt, for: .pendingSession)
        RevolutDeviceOperations.unpersisted[ObjectIdentifier(store)] = nil
    }

    private func closeSession(_ sessionID: UUID, appID: UUID) async throws {
        let credential = try credential()
        guard credential.appID == appID else { throw FlowError.changedKey }
        do {
            try await api(credential).close(sessionID: sessionID)
        } catch RevolutAPIError.providerStatus(404) {
            // The session no longer exists at the provider.
        }
    }

    func clearObservation() {
        observationGeneration += 1
        observation = nil
    }

    func hideBalances() {
        clearObservation()
        cloudBalance = nil
        cloudReady = cloud == nil
    }

    func cloudAccountChanged() {
        accountEpoch += 1
        hideBalances()
        currentOwner = nil
        cloudRevision = nil
        hasCredential = false
        // The notification does not identify a new owner. Check the original owner
        // and source again before exchanging a callback from the open browser.
        if pending != nil { return }
        if RevolutDeviceOperations.authorizing === self { RevolutDeviceOperations.authorizing = nil }
        usingThisDevice = false
        expectedOwner = nil
        expectedSource = nil
        if consent != nil {
            consent = nil
            hasInterruptedConsent = true
        }
    }

    private func verifyStoredLink(_ link: RevolutAssetLink) throws {
        let stored = try store.load(RevolutAssetLink.self, for: .link)
        guard stored?.sessionID == link.sessionID, stored?.cloudGeneration == link.cloudGeneration,
              stored?.disconnectState == link.disconnectState else {
            self.link = stored
            throw FlowError.changedLink
        }
    }

    private func readCloud(using cloud: RevolutCloudBalanceStore) async throws {
        do {
            let generation = observationGeneration
            let state = try await cloud.state(assetID: assetID)
            guard generation == observationGeneration else { throw CancellationError() }
            if pending != nil, state.owner != expectedOwner || state.revision != expectedSource {
                if RevolutDeviceOperations.authorizing === self { RevolutDeviceOperations.authorizing = nil }
                pending = nil
                authorizedAppID = nil
                usingThisDevice = false
                throw state.owner != expectedOwner
                    ? RevolutCloudBalanceError.accountChanged : RevolutCloudBalanceError.sourceChanged
            }
            cloudBalance = state.balance
            cloudRevision = state.revision
            currentOwner = state.owner
            hasCredential = credentialOwner == state.owner
            cloudReady = true
        } catch {
            cloudReady = false
            cloudBalance = nil
            throw error
        }
    }

    private func verifyChosenSource(using cloud: RevolutCloudBalanceStore) async throws {
        try await readCloud(using: cloud)
        guard let expectedOwner, expectedOwner == currentOwner, expectedSource == cloudRevision else {
            usingThisDevice = false
            throw RevolutCloudBalanceError.sourceChanged
        }
    }

    private func claim(_ link: RevolutAssetLink, balance: RevolutObservation,
                       using cloud: RevolutCloudBalanceStore, visibility: Int) async throws {
        do {
            let snapshot = try makeSnapshot(link, balance: balance)
            guard let owner = link.cloudOwner else { throw RevolutCloudBalanceError.accountChanged }
            try await cloud.claim(snapshot, replacing: link.previousCloudRevision, owner: owner,
                                  initialAssignments: link.initialAssignments)
            try verifyStoredLink(link)
            var completed = link
            completed.claimPending = nil
            completed.initialAssignments = nil
            try store.save(completed, for: .link)
            self.link = completed
            if visibility == observationGeneration {
                cloudBalance = snapshot
                cloudRevision = snapshot.generation
                cloudReady = true
            }
        } catch {
            cloudReady = false
            cloudBalance = nil
            throw error
        }
    }

    private func makeSnapshot(_ link: RevolutAssetLink, balance: RevolutObservation) throws -> RevolutCloudBalance {
        guard let generation = link.cloudGeneration else { throw FlowError.notSource }
        let sourceID: UUID
        if let deviceID {
            sourceID = deviceID
        } else if let stored = try store.load(UUID.self, for: .sourceDevice) {
            sourceID = stored
        } else {
            sourceID = UUID()
            try store.save(sourceID, for: .sourceDevice)
        }
        deviceID = sourceID
        var expiry = min(link.expiresAt, balance.consentExpiresAt ?? link.expiresAt)
        if let cloudBalance, link.owns(cloudBalance, deviceID: sourceID) {
            expiry = min(expiry, cloudBalance.consentExpiresAt)
        }
        return RevolutCloudBalance(assetID: link.assetID, sourceID: sourceID, sourceLabel: deviceLabel,
                                  generation: generation, currency: link.account.currency,
                                  minorUnits: balance.minorUnits, observedAt: balance.observedAt,
                                  consentExpiresAt: expiry, fundingQualified: balance.fundingQualified)
    }

    private func credential() throws -> RevolutCredential {
        guard let stored = try store.load(RevolutCredential.self, for: .credential) else {
            throw FlowError.changedKey
        }
        return stored
    }

    private func authorizationCredential() throws -> RevolutCredential {
        let current = try credential()
        guard current.appID == authorizedAppID else { throw FlowError.changedKey }
        return current
    }

    private func perform(readOnly: Bool = false, _ operation: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        if !readOnly { await RevolutDeviceOperations.acquire() }
        defer {
            if !readOnly { RevolutDeviceOperations.release() }
            isBusy = false
        }
        do {
            try Task.checkCancellation()
            try await operation()
        } catch let error as RevolutAPIError {
            problem = error.localizedDescription
        } catch let error as FlowError {
            problem = error.localizedDescription
        } catch let error as RevolutCloudBalanceError {
            problem = error.localizedDescription
        } catch {
            problem = "Revolut could not be updated. Try again."
        }
    }

    private enum FlowError: LocalizedError {
        case existingLink, expired, changedKey, changedLink, notSource, receiptNotSaved

        var errorDescription: String? {
            switch self {
            case .existingLink: "Revolut is already linked on this device."
            case .expired: "Revolut access expired. Disconnect and connect again."
            case .changedKey: "The Enable Banking key changed or is no longer available."
            case .changedLink: "The Revolut link changed in another window. Open it again."
            case .notSource: "This device is no longer the source of the balance."
            case .receiptNotSaved: "Session cleanup could not be saved to Keychain. Retry before quitting, or revoke access in Revolut."
            }
        }
    }
}
