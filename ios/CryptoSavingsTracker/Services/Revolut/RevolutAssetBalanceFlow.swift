import Foundation
import Observation

struct RevolutAssetLink: Codable {
    static let currency = "EUR"

    let assetID: UUID
    let appID: UUID
    let sessionID: UUID
    let expiresAt: Date
    let account: RevolutAccount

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

    private(set) var hasCredential = false
    private(set) var isLoaded = false
    private(set) var isBusy = false
    private(set) var problem: String?
    private(set) var link: RevolutAssetLink?
    private(set) var pending: RevolutAuthorization?
    private(set) var consent: RevolutConsent?
    private(set) var observation: RevolutObservation?
    private(set) var needsManualRevocation = false
    private var authorizedAppID: UUID?
    private var observationGeneration = 0

    init(assetID: UUID) {
        self.assetID = assetID
    }

    func load() {
        guard !isLoaded else { return }
        do {
            link = try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)
            hasCredential = try RevolutLocalStore.load(RevolutCredential.self, for: .credential) != nil
            problem = nil
            isLoaded = true
        } catch {
            problem = "Revolut settings could not be read from Keychain."
        }
    }

    func importKey(from url: URL) {
        guard !isBusy, isLoaded, link == nil, pending == nil, consent == nil else { return }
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
        guard pending == nil, consent == nil else { return }
        await perform {
            guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link) == nil else {
                throw FlowError.existingLink
            }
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
        guard let consent, consent.accounts.contains(where: { $0.id == account.id }) else { return }
        let generation = observationGeneration
        await perform {
            let credential = try authorizationCredential()
            guard consent.expiresAt > Date() else { throw FlowError.expired }
            let candidate = RevolutAssetLink(
                assetID: assetID, appID: credential.appID, sessionID: consent.id,
                expiresAt: consent.expiresAt, account: account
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
        }
    }

    func refresh() async {
        guard let link, link.assetID == assetID else { return }
        let generation = observationGeneration
        await perform {
            observation = nil
            guard link.expiresAt > Date() else { throw FlowError.expired }
            let credential = try credential()
            guard credential.appID == link.appID else { throw FlowError.changedKey }
            let balance = try await RevolutAPI(credential: credential).balance(
                for: link.account, sessionID: link.sessionID, currency: RevolutAssetLink.currency
            )
            guard link.expiresAt > Date() else { throw FlowError.expired }
            guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)?.sessionID == link.sessionID else {
                throw FlowError.changedLink
            }
            if generation == observationGeneration { observation = balance }
        }
    }

    func disconnect(onlyOnDevice: Bool = false) async {
        guard let link else { return }
        await perform {
            clearObservation()
            try verifyStoredLink(link)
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

    private func verifyStoredLink(_ link: RevolutAssetLink) throws {
        guard try RevolutLocalStore.load(RevolutAssetLink.self, for: .link)?.sessionID == link.sessionID else {
            self.link = nil
            throw FlowError.changedLink
        }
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
        } catch {
            problem = "Revolut could not be updated. Try again."
        }
    }

    private enum FlowError: LocalizedError {
        case existingLink, expired, changedKey, changedLink

        var errorDescription: String? {
            switch self {
            case .existingLink: "Revolut is already linked on this device."
            case .expired: "Revolut access expired. Disconnect and connect again."
            case .changedKey: "The Enable Banking key changed or is no longer available."
            case .changedLink: "The Revolut link changed in another window. Open it again."
            }
        }
    }
}
