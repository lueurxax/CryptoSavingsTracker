import Foundation

struct RevolutAuthorization: Sendable {
    let authorizationURL: URL
    var redirectURL: URL { RevolutAPI.redirectURL }
    fileprivate let state: String
    fileprivate let requestedExpiry: Date
}

struct RevolutConsent: Sendable {
    let id: UUID
    let expiresAt: Date
    let accounts: [RevolutAccount]
}

struct RevolutAccount: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let identity: String
    let currency: String
    let label: String
    var deposit: RevolutDeposit? = nil

    var canBackAsset: Bool {
        guard let deposit, RevolutCurrency.minorUnitDigits(for: currency) != nil else {
            return false
        }
        return deposit.resourceCurrency == currency || deposit.resourceCurrency == "XXX"
    }
}

/// Present only for a verified personal CY deposit account with no reported usable credit facility.
struct RevolutDeposit: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case current = "CACC", savings = "SVGS" }
    enum CreditEvidence: String, Codable {
        case notReported
        // Preserve the Keychain encoding used by existing links.
        case explicitZero = "explicitZeroEUR"
    }
    let kind: Kind
    let resourceCurrency: String
    let creditEvidence: CreditEvidence
}

struct RevolutObservation: Codable, Equatable, Sendable {
    let minorUnits: Int64
    /// Local response receipt time. The bank may omit a last-change timestamp.
    let observedAt: Date
    var fundingQualified = false
    var consentExpiresAt: Date?
}

enum RevolutAPIError: LocalizedError, Equatable, Sendable {
    case applicationNotReady
    case redirectNotRegistered
    case invalidConsentValidity
    case revolutUnavailable
    case unsupportedPSUHeaders
    case invalidAuthorizationURL
    case invalidCallback
    case authorizationDenied
    case providerUnavailable
    case providerStatus(Int)
    case invalidProviderResponse
    case consentNotVerified
    case accountsNotVerified
    case accountChoicesIndistinguishable
    case availableBalanceNotVerified
    case depositNotVerified
    case sessionExchangeUnconfirmed
    case sessionCleanupUnconfirmed

    nonisolated var errorDescription: String? {
        switch self {
        case .applicationNotReady:
            "Check that your Enable Banking app is active in Production and allows account information access in Cyprus."
        case .redirectNotRegistered:
            "In Enable Banking Control Panel, choose your API application → Edit. Add \(RevolutAPI.redirectURL.absoluteString) to Allowed redirect URLs and save."
        case .invalidConsentValidity:
            "Enable Banking returned an unusable maximum consent duration for Revolut."
        case .revolutUnavailable:
            "Enable Banking did not report an available personal Revolut connection for Cyprus."
        case .unsupportedPSUHeaders:
            "This connection requires information the app cannot send for a balance refresh."
        case .invalidAuthorizationURL:
            "Enable Banking returned an unrecognized authorization address."
        case .invalidCallback:
            "This return address does not match the authorization you started."
        case .authorizationDenied:
            "Revolut balance access was not granted."
        case .providerUnavailable:
            "Could not reach Enable Banking. Check your connection and retry."
        case .providerStatus(let status):
            "Enable Banking refused the request (HTTP \(status))."
        case .invalidProviderResponse:
            "Enable Banking returned an unexpected response."
        case .consentNotVerified:
            "An active consent for balance access could not be verified."
        case .accountsNotVerified:
            "No eligible, verified Revolut account was available in the selected currency."
        case .accountChoicesIndistinguishable:
            "The returned accounts cannot be distinguished. Authorize only the account you want to connect."
        case .availableBalanceNotVerified:
            "Revolut did not provide one exact available balance in the selected currency."
        case .depositNotVerified:
            "An eligible deposit account in the selected currency could not be verified. Reconnect and select a personal current or savings account."
        case .sessionExchangeUnconfirmed:
            "Enable Banking did not confirm the session. Check and, if needed, revoke access in Revolut before retrying."
        case .sessionCleanupUnconfirmed:
            "Enable Banking did not confirm that the session closed. Check and revoke access in Revolut."
        }
    }
}

@MainActor
struct RevolutAPI {
    nonisolated static let redirectURL = URL(string: "https://lueurxax.github.io/revolut/callback.html")!

    private static let apiOrigin = "https://api.enablebanking.com"
    private static let bank = ProviderBank(name: "Revolut", country: "CY")
    private static let consentHosts = ["auth.enablebanking.com", "tilisy.enablebanking.com"]
    private nonisolated static let maximumResponseBytes = 1_048_576

    private let appID: UUID
    private let requestsEnabled: Bool
    private let sign: (Data) throws -> Data
    private let now: () -> Date
    private let send: (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(credential: RevolutCredential) {
        self.init(appID: credential.appID, requestsEnabled: !RevolutRuntime.isIsolated,
                  sign: credential.sign, now: Date.init) { request in
            try await Self.sendRequest(request, in: Self.session)
        }
    }

    init(
        appID: UUID,
        requestsEnabled: Bool = true,
        sign: @escaping (Data) throws -> Data,
        now: @escaping () -> Date,
        send: @escaping (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) {
        self.appID = appID
        self.requestsEnabled = requestsEnabled
        self.sign = sign
        self.now = now
        self.send = send
    }

    func beginAuthorization() async throws -> RevolutAuthorization {
        let application: Application = try await get("/application")
        guard application.active, application.kid == appID, application.environment == "PRODUCTION",
              application.countries.contains(Self.bank.country), application.services.contains("AIS") else {
            throw RevolutAPIError.applicationNotReady
        }
        guard application.redirectURLs.contains(Self.redirectURL.absoluteString) else {
            throw RevolutAPIError.redirectNotRegistered
        }

        let directory: Directory = try await get("/aspsps?country=CY&psu_type=personal&service=AIS")
        let matches = directory.aspsps.filter {
            $0.name == Self.bank.name && $0.country == Self.bank.country && $0.psuTypes.contains("personal")
        }
        guard matches.count == 1, let bank = matches.first else {
            throw RevolutAPIError.revolutUnavailable
        }
        guard (bank.requiredPSUHeaders ?? []).allSatisfy({ $0.lowercased() == "psu-user-agent" }) else {
            throw RevolutAPIError.unsupportedPSUHeaders
        }

        let clockMargin = 5
        guard bank.maximumConsentValidity > clockMargin else { throw RevolutAPIError.invalidConsentValidity }
        let requestedExpiry = Date(timeIntervalSince1970:
            floor(now().timeIntervalSince1970) + TimeInterval(bank.maximumConsentValidity - clockMargin)
        )
        // RFC 3339 requires a four-digit year. Reject malformed bank metadata before formatting it.
        guard requestedExpiry.timeIntervalSince1970 <= 253_402_300_799 else { throw RevolutAPIError.invalidConsentValidity }
        let state = UUID().uuidString.lowercased()
        let draft: [String: Any] = [
            "aspsp": ["name": bank.name, "country": bank.country], "psu_type": "personal",
            "state": state, "redirect_url": Self.redirectURL.absoluteString,
            "access": ["valid_until": ISO8601DateFormatter().string(from: requestedExpiry),
                       "balances": true, "transactions": false]
        ]
        let response: AuthorizationResponse = try await post("/auth", body: draft)
        let address = try Self.authorizationURL(response.url)
        return RevolutAuthorization(authorizationURL: address, state: state, requestedExpiry: requestedExpiry)
    }

    func authorize(callback: URL, pending: RevolutAuthorization, currency: String,
                   onSessionIdentified: (UUID) throws -> Void = { _ in }) async throws -> RevolutConsent {
        let code = try Self.callbackCode(callback, pending: pending)
        guard RevolutCurrency.minorUnitDigits(for: currency) != nil, pending.requestedExpiry > now() else {
            throw RevolutAPIError.consentNotVerified
        }

        let data: Data
        let identifier: SessionIdentifier
        do {
            data = try await request("/sessions", method: "POST", body: Self.json(["code": code]))
            identifier = try Self.decode(SessionIdentifier.self, data)
        } catch {
            // A dropped, malformed, or cancelled exchange may have created a session without returning its ID.
            throw RevolutAPIError.sessionExchangeUnconfirmed
        }

        do {
            try onSessionIdentified(identifier.sessionID)
            let issued = try Self.decode(IssuedSession.self, data)
            let current: CurrentSession = try await get(Self.sessionPath(identifier.sessionID))
            let expiresAt = try validateSession(current)
            let issuedExpiry = try expiration(of: issued.access)
            guard issued.aspsp == Self.bank, issued.psuType == "personal",
                  expiresAt <= pending.requestedExpiry, issuedExpiry <= pending.requestedExpiry,
                  issued.access.explicitlyBalancesOnly || current.access.explicitlyBalancesOnly else {
                throw RevolutAPIError.consentNotVerified
            }
            let accounts = try Self.verifiedAccounts(issued: issued.accounts, current: current, currency: currency)
            return RevolutConsent(id: identifier.sessionID, expiresAt: min(expiresAt, issuedExpiry), accounts: accounts)
        } catch {
            // Use a separate task so cancellation of the caller cannot cancel cleanup of a known session.
            let cleanup = Task { try await close(sessionID: identifier.sessionID) }
            do {
                try await cleanup.value
            } catch {
                throw RevolutAPIError.sessionCleanupUnconfirmed
            }
            throw error
        }
    }

    func balance(for account: RevolutAccount, sessionID: UUID, currency: String) async throws -> RevolutObservation {
        guard currency == account.currency, account.canBackAsset, let linkedDeposit = account.deposit else {
            throw RevolutAPIError.depositNotVerified
        }
        let current: CurrentSession = try await get(Self.sessionPath(sessionID))
        let expiresAt = try validateSession(current)
        let currentAccount = try Self.verifyIdentity(account.id, primaryIdentity: account.identity, in: current)
        // accounts_data normally supplies only the UID and identity. The linked deposit terms originate
        // from this exact consent's AccountResource. Any newer account metadata can disqualify it.
        guard currentAccount.metadata.permits(linkedDeposit, holding: currency) else { throw RevolutAPIError.depositNotVerified }
        let path = "/accounts/\(account.id.uuidString.lowercased())/balances"
        let data = try await request(path, psuUserAgent: Self.userAgent)
        let response = try Self.decode(BalanceResponse.self, data)
        let amounts = response.balances.filter { $0.type == "ITAV" && $0.balanceAmount.currency == currency }
        let observedAt = now()
        guard amounts.count == 1, let amount = amounts.first, amount.applies(on: observedAt),
              let minorUnits = Self.exactMinorUnits(amount.balanceAmount.amount, currency: currency) else {
            throw RevolutAPIError.availableBalanceNotVerified
        }
        guard observedAt < expiresAt else { throw RevolutAPIError.consentNotVerified }
        return RevolutObservation(minorUnits: minorUnits, observedAt: observedAt, fundingQualified: true,
                                  consentExpiresAt: expiresAt)
    }

    func close(sessionID: UUID) async throws {
        let data = try await request(Self.sessionPath(sessionID), method: "DELETE")
        guard let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              response.isEmpty || response["message"] as? String == "OK" else {
            throw RevolutAPIError.sessionCleanupUnconfirmed
        }
    }

    private func validateSession(_ current: CurrentSession) throws -> Date {
        guard current.aspsp == Self.bank, current.psuType == "personal", current.status == "AUTHORIZED" else {
            throw RevolutAPIError.consentNotVerified
        }
        return try expiration(of: current.access)
    }

    private func expiration(of access: Access) throws -> Date {
        guard access.balances != false, access.transactions != true,
              let expiry = Self.parseTimestamp(access.validUntil), expiry > now() else {
            throw RevolutAPIError.consentNotVerified
        }
        return expiry
    }

    private static func parseTimestamp(_ timestamp: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: timestamp) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: timestamp)
    }

    private static func authorizationURL(_ address: String) throws -> URL {
        guard !hasUnsafeURLCharacters(address), let parts = URLComponents(string: address), parts.scheme == "https",
              let host = parts.host?.lowercased(), consentHosts.contains(host),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443, let url = parts.url else {
            throw RevolutAPIError.invalidAuthorizationURL
        }
        return url
    }

    private static func callbackCode(_ callback: URL, pending: RevolutAuthorization) throws -> String {
        guard callback.absoluteString.utf8.count <= 8_192, !hasUnsafeURLCharacters(callback.absoluteString),
              var parts = URLComponents(url: callback, resolvingAgainstBaseURL: false), parts.fragment == nil,
              let query = parts.queryItems, query.count <= 12 else {
            throw RevolutAPIError.invalidCallback
        }
        parts.query = nil
        let stateItems = query.filter { $0.name == "state" }
        guard parts.url?.absoluteString == pending.redirectURL.absoluteString,
              stateItems.count == 1, stateItems.first?.value == pending.state else {
            throw RevolutAPIError.invalidCallback
        }
        let errors = query.filter { $0.name == "error" }
        let codes = query.filter { $0.name == "code" }
        if errors.count == 1, errors.first?.value == "access_denied", codes.isEmpty {
            throw RevolutAPIError.authorizationDenied
        }
        guard errors.isEmpty, codes.count == 1, let code = codes.first?.value, !code.isEmpty,
              !hasUnsafeURLCharacters(code) else {
            throw RevolutAPIError.invalidCallback
        }
        return code
    }

    private static func hasUnsafeURLCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0)
            || CharacterSet.controlCharacters.contains($0) || $0 == "\\" }
    }

    private static func verifiedAccounts(issued: [IssuedAccount], current: CurrentSession,
                                         currency: String) throws -> [RevolutAccount] {
        var accounts: [RevolutAccount] = []
        for account in issued {
            guard let deposit = account.metadata.deposit(for: currency) else { continue }
            // Blocked and closed resources may omit their accessible account UID.
            guard let id = account.uid else { continue }
            guard let identity = account.identificationHash, !identity.isEmpty,
                  issued.filter({ $0.uid == id }).count == 1,
                  issued.filter({ $0.identificationHash == identity }).count == 1 else {
                throw RevolutAPIError.accountsNotVerified
            }
            let verified = try verifyIdentity(id, primaryIdentity: identity, in: current)
            guard verified.metadata.permits(deposit, holding: currency) else { continue }
            accounts.append(RevolutAccount(id: id, identity: identity, currency: currency,
                                           label: account.label(for: currency), deposit: deposit))
        }
        guard !accounts.isEmpty else { throw RevolutAPIError.accountsNotVerified }
        guard Set(accounts.map(\.label)).count == accounts.count else {
            throw RevolutAPIError.accountChoicesIndistinguishable
        }
        return accounts
    }

    private static func verifyIdentity(_ id: UUID, primaryIdentity: String, in current: CurrentSession) throws -> AccountAlias {
        let matches = current.accountsData.filter { $0.uid == id }
        guard !primaryIdentity.isEmpty, current.accounts.filter({ $0 == id }).count == 1,
              matches.count == 1, let match = matches.first, match.identificationHash == primaryIdentity,
              current.accountsData.filter({ $0.identificationHash == primaryIdentity }).count == 1 else {
            throw RevolutAPIError.accountsNotVerified
        }
        return match
    }

    private static func exactMinorUnits(_ value: String, currency: String) -> Int64? {
        guard let digits = RevolutCurrency.minorUnitDigits(for: currency), value.utf8.count <= 64,
              value.range(of: #"\A-?[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil else {
            return nil
        }
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        let fraction = pieces.count == 2 ? pieces[1] : ""
        guard fraction.dropFirst(digits).allSatisfy({ $0 == "0" }) else { return nil }
        let minorPart = String(fraction.prefix(digits)).padding(toLength: digits, withPad: "0", startingAt: 0)
        return Int64(String(pieces[0]) + minorPart)
    }

    private static func sessionPath(_ id: UUID) -> String { "/sessions/\(id.uuidString.lowercased())" }

    private static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #if os(macOS)
        let platform = "macOS"
        #else
        let platform = "iOS"
        #endif
        return "CryptoSavingsTracker/\(version ?? "1") (\(platform))"
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try Self.decode(T.self, await request(path))
    }

    private func post<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        try Self.decode(T.self, await request(path, method: "POST", body: Self.json(body)))
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil,
                         psuUserAgent: String? = nil) async throws -> Data {
        guard requestsEnabled else { throw RevolutAPIError.providerUnavailable }
        guard let url = URL(string: Self.apiOrigin + path) else { throw RevolutAPIError.invalidProviderResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let psuUserAgent { request.setValue(psuUserAgent, forHTTPHeaderField: "Psu-User-Agent") }

        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as RevolutAPIError {
            throw error
        } catch {
            throw RevolutAPIError.providerUnavailable
        }
        guard response.url == url, data.count <= Self.maximumResponseBytes else {
            throw RevolutAPIError.invalidProviderResponse
        }
        guard response.statusCode == 200 else { throw RevolutAPIError.providerStatus(response.statusCode) }
        return data
    }

    private func token() throws -> String {
        let seconds = Int(now().timeIntervalSince1970.rounded(.down))
        let header = try Self.json(["typ": "JWT", "alg": "RS256", "kid": appID.uuidString.lowercased()])
        let claims = try Self.json(["iss": "enablebanking.com", "aud": "api.enablebanking.com", "iat": seconds,
                                    "exp": seconds + 60])
        let message = Self.base64URL(header) + "." + Self.base64URL(claims)
        return message + "." + Self.base64URL(try sign(Data(message.utf8)))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func json(_ body: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            // Decoding errors may include original bank data. Keep diagnostics generic.
            throw RevolutAPIError.invalidProviderResponse
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: RejectRedirect(), delegateQueue: nil)
    }()

    private nonisolated static func sendRequest(_ request: URLRequest, in session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        do {
            guard let http = response as? HTTPURLResponse else { throw RevolutAPIError.invalidProviderResponse }
            let data = try await readBody(bytes, expectedLength: response.expectedContentLength)
            return (data, http)
        } catch {
            bytes.task.cancel()
            throw error
        }
    }

    nonisolated static func readBody<Bytes: AsyncSequence>(_ bytes: Bytes, expectedLength: Int64,
                                                           limit: Int = maximumResponseBytes) async throws -> Data
    where Bytes.Element == UInt8 {
        guard expectedLength <= limit else { throw RevolutAPIError.invalidProviderResponse }
        var data = Data()
        if expectedLength > 0 { data.reserveCapacity(Int(expectedLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw RevolutAPIError.invalidProviderResponse }
            data.append(byte)
        }
        return data
    }
}

private final class RejectRedirect: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                               willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                               completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct Application: Decodable {
    let kid: UUID
    let environment: String
    let active: Bool
    let countries: [String]
    let services: [String]
    let redirectURLs: [String]

    enum CodingKeys: String, CodingKey {
        case kid, environment, active, countries, services
        case redirectURLs = "redirect_urls"
    }
}

private struct Directory: Decodable {
    let aspsps: [Institution]

    struct Institution: Decodable {
        let name: String
        let country: String
        let psuTypes: [String]
        let maximumConsentValidity: Int
        let requiredPSUHeaders: [String]?

        enum CodingKeys: String, CodingKey {
            case name, country
            case psuTypes = "psu_types"
            case maximumConsentValidity = "maximum_consent_validity"
            case requiredPSUHeaders = "required_psu_headers"
        }
    }
}

private struct ProviderBank: Decodable, Equatable {
    let name: String
    let country: String
}

private struct AuthorizationResponse: Decodable { let url: String }

private struct SessionIdentifier: Decodable {
    let sessionID: UUID

    enum CodingKeys: String, CodingKey { case sessionID = "session_id" }
}

private struct Access: Decodable {
    let validUntil: String
    let balances: Bool?
    let transactions: Bool?
    var explicitlyBalancesOnly: Bool { balances == true && transactions == false }

    enum CodingKeys: String, CodingKey {
        case validUntil = "valid_until"
        case balances, transactions
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        validUntil = try fields.decode(String.self, forKey: .validUntil)
        balances = fields.contains(.balances) ? try fields.decode(Bool.self, forKey: .balances) : nil
        transactions = fields.contains(.transactions) ? try fields.decode(Bool.self, forKey: .transactions) : nil
    }
}

private struct IssuedSession: Decodable {
    let accounts: [IssuedAccount]
    let aspsp: ProviderBank
    let psuType: String
    let access: Access

    enum CodingKeys: String, CodingKey {
        case accounts, aspsp, access
        case psuType = "psu_type"
    }
}

private struct CurrentSession: Decodable {
    let accounts: [UUID]
    let accountsData: [AccountAlias]
    let aspsp: ProviderBank
    let psuType: String
    let access: Access
    let status: String

    enum CodingKeys: String, CodingKey {
        case accounts, aspsp, access, status
        case accountsData = "accounts_data"
        case psuType = "psu_type"
    }
}

private struct AccountAlias: Decodable {
    let uid: UUID
    let identificationHash: String
    let metadata: DepositMetadata

    enum CodingKeys: String, CodingKey {
        case uid
        case identificationHash = "identification_hash"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        uid = try fields.decode(UUID.self, forKey: .uid)
        identificationHash = try fields.decode(String.self, forKey: .identificationHash)
        metadata = try DepositMetadata(from: decoder)
    }
}

private struct DepositMetadata: Decodable {
    private let usage: String?
    private let holder: String?
    let currency: String?
    let cashAccountType: String?
    private let hasCreditLimit: Bool
    private let zeroCreditCurrency: String?

    enum CodingKeys: String, CodingKey {
        case usage, currency
        case holder = "psu_status"
        case cashAccountType = "cash_account_type"
        case creditLimit = "credit_limit"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func optionalField(_ key: CodingKeys) -> String? {
            guard fields.contains(key) else { return nil }
            return (try? fields.decode(String.self, forKey: key)) ?? ""
        }

        // Revolut may explicitly return null for the optional holder role and credit limit.
        func isReported(_ key: CodingKeys) throws -> Bool {
            guard fields.contains(key) else { return false }
            return try !fields.decodeNil(forKey: key)
        }

        usage = optionalField(.usage)
        holder = try isReported(.holder) ? optionalField(.holder)?.lowercased() : nil
        currency = optionalField(.currency)
        cashAccountType = optionalField(.cashAccountType)
        hasCreditLimit = try isReported(.creditLimit)
        if hasCreditLimit, let limit = try? fields.decode(BalanceResponse.Amount.self, forKey: .creditLimit),
           limit.amount.utf8.count <= 64,
           limit.amount.range(of: #"\A0+(?:\.0+)?\z"#, options: .regularExpression) != nil {
            zeroCreditCurrency = limit.currency
        } else {
            zeroCreditCurrency = nil
        }
    }

    func deposit(for holding: String) -> RevolutDeposit? {
        guard usage == "PRIV", holder == nil || holder == "account holder", let currency,
              currency == holding || currency == "XXX", !hasCreditLimit || zeroCreditCurrency == holding,
              let kind = cashAccountType.flatMap(RevolutDeposit.Kind.init(rawValue:)) else { return nil }
        return RevolutDeposit(kind: kind, resourceCurrency: currency,
                              creditEvidence: hasCreditLimit ? .explicitZero : .notReported)
    }

    func permits(_ linked: RevolutDeposit, holding: String) -> Bool {
        (!hasCreditLimit || zeroCreditCurrency == holding) &&
            (holder == nil || holder == "account holder") && (usage == nil || usage == "PRIV") &&
            (currency == nil || currency == linked.resourceCurrency) &&
            (cashAccountType == nil || cashAccountType == linked.kind.rawValue)
    }
}

private struct IssuedAccount: Decodable {
    let uid: UUID?
    let identificationHash: String?
    let metadata: DepositMetadata
    let accountID: AccountID?
    let product: String?

    enum CodingKeys: String, CodingKey {
        case uid, product
        case identificationHash = "identification_hash"
        case accountID = "account_id"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        uid = try fields.decodeIfPresent(UUID.self, forKey: .uid)
        identificationHash = try fields.decodeIfPresent(String.self, forKey: .identificationHash)
        accountID = try fields.decodeIfPresent(AccountID.self, forKey: .accountID)
        product = try fields.decodeIfPresent(String.self, forKey: .product)
        metadata = try DepositMetadata(from: decoder)
    }

    struct AccountID: Decodable {
        let iban: String?
        let other: OtherID?

        struct OtherID: Decodable { let identification: String }
    }

    private var typeLabel: String {
        metadata.cashAccountType == "SVGS" ? "Savings account" : "Current account"
    }

    func label(for requestedCurrency: String) -> String {
        var parts = [typeLabel]
        if let number = accountID?.iban ?? accountID?.other?.identification {
            let suffix = String(number.filter { !$0.isWhitespace }.suffix(4))
            if suffix.range(of: #"\A[A-Za-z0-9]{4}\z"#, options: .regularExpression) != nil {
                parts.append("•••• \(suffix)")
            }
        }
        if let product {
            let safeProduct = String(product.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)
            if !safeProduct.isEmpty { parts.append(String(safeProduct)) }
        }
        parts.append(metadata.currency == "XXX" ? "\(requestedCurrency) (multi-currency)" : requestedCurrency)
        return parts.joined(separator: " / ")
    }
}

private struct BalanceResponse: Decodable {
    let balances: [BankBalance]

    struct BankBalance: Decodable {
        let type: String
        let balanceAmount: Amount
        let referenceDate: String?

        enum CodingKeys: String, CodingKey {
            case type = "balance_type"
            case balanceAmount = "balance_amount"
            case referenceDate = "reference_date"
        }

        func applies(on date: Date) -> Bool {
            guard let referenceDate else { return true }
            guard let zone = TimeZone(identifier: "Asia/Nicosia") else { return false }
            let day = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
            return referenceDate == date.formatted(day)
        }
    }

    struct Amount: Decodable {
        let currency: String
        let amount: String
    }
}
