import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

struct RevolutAssetLink: Codable {
    static let currency = "EUR"

    let assetID: UUID
    let appID: UUID
    let sessionID: UUID
    let expiresAt: Date
    let account: RevolutAccount
    let cloudGeneration: UUID?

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
    }

    static func supports(currency: String, isManuallyTracked: Bool) -> Bool {
        isManuallyTracked && currency.uppercased() == Self.currency
    }

    static func displayAmount(minorUnits: Int64) -> Decimal {
        Decimal(minorUnits) / 100
    }
}

@MainActor
@Observable
final class RevolutAssetBalanceFlow {
    let assetID: UUID
    private let cloud: RevolutCloudBalanceStore?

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
    private var deviceID: UUID?
    private var expectedSource: UUID?
    private var authorizedAppID: UUID?
    private var observationGeneration = 0

    init(assetID: UUID) {
        self.assetID = assetID
        cloud = PersistenceRuntimeEnvironment.current().isTestRun ? nil : RevolutCloudBalanceStore()
    }

    var localAssetLink: RevolutAssetLink? { link?.assetID == assetID ? link : nil }
    var canReadBank: Bool {
        guard let localAssetLink else { return false }
        return cloud == nil || (cloudReady && localAssetLink.owns(cloudBalance, deviceID: deviceID))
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
            link = try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)
            hasCredential = try RevolutLocalStore.load(RevolutCredential.self, for: .credential) != nil
            deviceID = try RevolutLocalStore.load(UUID.self, for: .sourceDevice)
            cloudReady = cloud == nil
            problem = nil
            isLoaded = true
        } catch {
            problem = "Revolut settings could not be read from Keychain."
        }
    }

    func reloadCloud() async {
        guard let cloud else { return }
        await perform { try await readCloud(using: cloud) }
    }

    func chooseThisDevice() {
        guard cloudReady, !isBusy, link == nil || localAssetLink != nil else { return }
        expectedSource = cloudBalance?.generation
        usingThisDevice = true
        problem = nil
    }

    func importKey(from url: URL) {
        guard usingThisDevice, !isBusy, isLoaded, link == nil, pending == nil, consent == nil else { return }
        do {
            guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link) == nil else {
                throw FlowError.existingLink
            }
            try RevolutLocalStore.save(RevolutCredential.importFile(url), for: .credential)
            hasCredential = true
            problem = nil
        } catch {
            problem = "Choose a valid Enable Banking PEM file with the application UUID as its filename."
        }
    }

    func removeKey() {
        guard !isBusy, link == nil, pending == nil, consent == nil else { return }
        do {
            guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link) == nil else {
                throw FlowError.existingLink
            }
            try RevolutLocalStore.remove(.credential)
            hasCredential = false
            problem = nil
        } catch {
            problem = "The key could not be removed from Keychain."
        }
    }

    func begin() async {
        guard usingThisDevice, cloudReady, pending == nil, consent == nil else { return }
        await perform {
            guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link) == nil else {
                throw FlowError.existingLink
            }
            if let cloud { try await verifyChosenSource(using: cloud) }
            let credential = try credential()
            pending = try await RevolutAPI(credential: credential).beginAuthorization()
            authorizedAppID = credential.appID
        }
    }

    func openFailed() {
        pending = nil
        authorizedAppID = nil
        problem = "The authorization window closed. Start a new connection to try again."
    }

    func authorize(with callback: URL) async {
        guard let pending else { return }
        await perform {
            self.pending = nil
            let credential = try authorizationCredential()
            consent = try await RevolutAPI(credential: credential).authorize(
                callback: callback, pending: pending, currency: RevolutAssetLink.currency
            )
        }
    }

    func select(_ account: RevolutAccount) async {
        guard usingThisDevice, let consent, consent.accounts.contains(where: { $0.id == account.id }) else { return }
        let generation = observationGeneration
        await perform {
            if let cloud { try await verifyChosenSource(using: cloud) }
            let credential = try authorizationCredential()
            guard consent.expiresAt > Date() else { throw FlowError.expired }
            let candidate = RevolutAssetLink(
                assetID: assetID, appID: credential.appID, sessionID: consent.id,
                expiresAt: consent.expiresAt, account: account, cloudGeneration: cloud == nil ? nil : UUID()
            )
            let balance = try await RevolutAPI(credential: credential).balance(
                for: candidate.account, sessionID: candidate.sessionID, currency: RevolutAssetLink.currency
            )
            guard candidate.expiresAt > Date() else { throw FlowError.expired }
            guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link) == nil else {
                throw FlowError.existingLink
            }
            guard try self.credential().appID == candidate.appID else { throw FlowError.changedKey }
            try RevolutLocalStore.save(candidate, for: .link)
            link = candidate
            if generation == observationGeneration { observation = balance }
            self.consent = nil
            authorizedAppID = nil
            usingThisDevice = false
            if let cloud { try await claim(candidate, balance: balance, using: cloud) }
        }
    }

    func activateLocalSource() async {
        guard usingThisDevice, let cloud, let link = localAssetLink, !canReadBank else { return }
        let generation = observationGeneration
        await perform {
            try verifyStoredLink(link)
            try await verifyChosenSource(using: cloud)
            guard link.expiresAt > Date() else { throw FlowError.expired }
            let credential = try credential()
            guard credential.appID == link.appID else { throw FlowError.changedKey }
            let balance = try await RevolutAPI(credential: credential).balance(
                for: link.account, sessionID: link.sessionID, currency: RevolutAssetLink.currency
            )
            guard link.expiresAt > Date() else { throw FlowError.expired }
            try verifyStoredLink(link)
            let candidate = RevolutAssetLink(assetID: link.assetID, appID: link.appID, sessionID: link.sessionID,
                                            expiresAt: link.expiresAt, account: link.account, cloudGeneration: UUID())
            try RevolutLocalStore.save(candidate, for: .link)
            self.link = candidate
            usingThisDevice = false
            try await claim(candidate, balance: balance, using: cloud)
            if generation == observationGeneration { observation = balance }
        }
    }

    func refresh() async {
        guard let link, link.assetID == assetID else { return }
        let generation = observationGeneration
        await perform {
            observation = nil
            guard link.expiresAt > Date() else { throw FlowError.expired }
            if let cloud {
                try await readCloud(using: cloud)
                guard link.owns(cloudBalance, deviceID: deviceID) else { throw FlowError.notSource }
            }
            let credential = try credential()
            guard credential.appID == link.appID else { throw FlowError.changedKey }
            let balance = try await RevolutAPI(credential: credential).balance(
                for: link.account, sessionID: link.sessionID, currency: RevolutAssetLink.currency
            )
            guard link.expiresAt > Date() else { throw FlowError.expired }
            try verifyStoredLink(link)
            if let cloud {
                do {
                    let snapshot = try makeSnapshot(link, balance: balance)
                    try await cloud.publish(snapshot)
                    cloudBalance = snapshot
                } catch {
                    cloudReady = false
                    cloudBalance = nil
                    throw error
                }
            }
            if generation == observationGeneration { observation = balance }
        }
    }

    func disconnect(onlyOnDevice: Bool = false) async {
        guard let link else { return }
        await perform {
            clearObservation()
            try verifyStoredLink(link)
            if let cloud, link.cloudGeneration != nil {
                let snapshot = try await cloud.read(assetID: link.assetID)
                if link.owns(snapshot, deviceID: deviceID), let deviceID, let generation = link.cloudGeneration {
                    try await cloud.release(assetID: link.assetID, sourceID: deviceID, generation: generation)
                    if link.assetID == assetID { cloudBalance = nil }
                }
            }
            if !onlyOnDevice, link.expiresAt > Date() {
                do {
                    let credential = try credential()
                    guard credential.appID == link.appID else { throw FlowError.changedKey }
                    try await RevolutAPI(credential: credential).close(sessionID: link.sessionID)
                } catch RevolutAPIError.providerStatus(404) {
                    // Enable Banking no longer has this session.
                } catch {
                    needsManualRevocation = true
                    throw RevolutAPIError.sessionCleanupUnconfirmed
                }
            }
            try verifyStoredLink(link)
            try RevolutLocalStore.remove(.link)
            self.link = nil
            needsManualRevocation = false
            usingThisDevice = false
        }
    }

    func abandon() async -> Bool {
        guard !isBusy else { return false }
        pending = nil
        guard let consent else {
            authorizedAppID = nil
            return true
        }
        await perform {
            if consent.expiresAt > Date() {
                do {
                    try await RevolutAPI(credential: authorizationCredential()).close(sessionID: consent.id)
                } catch RevolutAPIError.providerStatus(404) {
                    // Enable Banking no longer has this session.
                } catch {
                    needsManualRevocation = true
                    throw RevolutAPIError.sessionCleanupUnconfirmed
                }
            }
            self.consent = nil
            authorizedAppID = nil
            needsManualRevocation = false
        }
        return self.consent == nil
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

    private func verifyStoredLink(_ link: RevolutAssetLink) throws {
        let stored = try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)
        guard stored?.sessionID == link.sessionID, stored?.cloudGeneration == link.cloudGeneration else {
            self.link = nil
            throw FlowError.changedLink
        }
    }

    private func readCloud(using cloud: RevolutCloudBalanceStore) async throws {
        do {
            cloudBalance = try await cloud.read(assetID: assetID)
            cloudReady = true
        } catch {
            cloudReady = false
            cloudBalance = nil
            throw error
        }
    }

    private func verifyChosenSource(using cloud: RevolutCloudBalanceStore) async throws {
        try await readCloud(using: cloud)
        guard expectedSource == cloudBalance?.generation else {
            usingThisDevice = false
            throw RevolutCloudBalanceError.sourceChanged
        }
    }

    private func claim(_ link: RevolutAssetLink, balance: RevolutObservation,
                       using cloud: RevolutCloudBalanceStore) async throws {
        do {
            let snapshot = try makeSnapshot(link, balance: balance)
            try await cloud.claim(snapshot, replacing: expectedSource)
            cloudBalance = snapshot
            cloudReady = true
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
        } else if let stored = try RevolutLocalStore.load(UUID.self, for: .sourceDevice) {
            sourceID = stored
        } else {
            sourceID = UUID()
            try RevolutLocalStore.save(sourceID, for: .sourceDevice)
        }
        deviceID = sourceID
        return RevolutCloudBalance(assetID: link.assetID, sourceID: sourceID, sourceLabel: deviceLabel,
                                  generation: generation, minorUnits: balance.minorUnits, observedAt: balance.observedAt,
                                  consentExpiresAt: link.expiresAt)
    }

    private func credential() throws -> RevolutCredential {
        guard let stored = try RevolutLocalStore.load(RevolutCredential.self, for: .credential) else {
            throw FlowError.changedKey
        }
        return stored
    }

    private func authorizationCredential() throws -> RevolutCredential {
        let current = try credential()
        guard current.appID == authorizedAppID else { throw FlowError.changedKey }
        return current
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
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
        case existingLink, expired, changedKey, changedLink, notSource

        var errorDescription: String? {
            switch self {
            case .existingLink: "Revolut is already linked on this device."
            case .expired: "Revolut access expired. Disconnect and connect again."
            case .changedKey: "The Enable Banking key changed or is no longer available."
            case .changedLink: "The Revolut link changed in another window. Open it again."
            case .notSource: "This device is no longer the source of the balance."
            }
        }
    }
}
