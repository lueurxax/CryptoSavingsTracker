import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutAPITests: XCTestCase {
    func testBeginsShortBalanceOnlyConsentWithRegisteredRedirectAndSignedRequests() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()

        XCTAssertEqual(pending.authorizationURL.absoluteString, "https://auth.enablebanking.com/start")
        XCTAssertEqual(pending.redirectURL.absoluteString, Stub.nativeRedirect)
        XCTAssertEqual(stub.requests.map(\.httpMethod), ["GET", "GET", "POST"])
        XCTAssertEqual(stub.requests.map { $0.url?.host }, Array(repeating: "api.enablebanking.com", count: 3))
        let directory = try XCTUnwrap(stub.requests[1].url?.query)
        XCTAssertTrue(directory.contains("country=CY"))
        XCTAssertTrue(directory.contains("psu_type=personal"))
        let body = try stub.authorizationBody()
        let access = try XCTUnwrap(body["access"] as? [String: Any])
        XCTAssertEqual(access["balances"] as? Bool, true)
        XCTAssertEqual(access["transactions"] as? Bool, false)
        XCTAssertEqual(body["redirect_url"] as? String, Stub.nativeRedirect)
        XCTAssertEqual(body["psu_type"] as? String, "personal")
        XCTAssertEqual(Set(stub.requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") }).count, 1)
        let header = try XCTUnwrap(stub.requests.first?.value(forHTTPHeaderField: "Authorization"))
        let pieces = String(header.dropFirst("Bearer ".count)).split(separator: ".")
        XCTAssertEqual(pieces.count, 3)
        let decodedHeader = try Stub.decodedJWTPart(pieces[0])
        XCTAssertEqual(decodedHeader["alg"] as? String, "RS256")
        XCTAssertEqual(UUID(uuidString: decodedHeader["kid"] as? String ?? ""), Stub.appID)
        let claims = try Stub.decodedJWTPart(pieces[1])
        XCTAssertEqual(claims["aud"] as? String, "api.enablebanking.com")
        XCTAssertEqual(claims["exp"] as? Int, (claims["iat"] as? Int ?? 0) + 60)
    }

    func testSelectsOnlyVerifiedAccountsAndReadsOneExactEuroBalance() async throws {
        let stub = Stub()
        stub.redirects = [Stub.loopbackRedirect]
        stub.secondAccountType = "SVGS"
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")

        XCTAssertEqual(pending.redirectURL.absoluteString, Stub.loopbackRedirect)
        XCTAssertEqual(consent.id, Stub.sessionID)
        XCTAssertEqual(consent.accounts.map(\.id), [Stub.firstID, Stub.secondID])
        XCTAssertEqual(consent.accounts.map(\.currency), ["EUR", "EUR"])
        let second = try XCTUnwrap(consent.accounts.last)
        XCTAssertTrue(second.label.contains("Savings account"))
        XCTAssertTrue(second.label.contains("2222"))
        XCTAssertFalse(second.label.contains("LOCAL00002222"))

        let result = try await stub.api.balance(for: second, sessionID: consent.id, currency: "EUR")
        XCTAssertEqual(result.minorUnits, 65_237)
        XCTAssertEqual(result.observedAt, Stub.now)
        let reads = stub.requests.filter { $0.url?.path.hasSuffix("/balances") == true }
        XCTAssertEqual(reads.map { $0.url?.path }, ["/accounts/\(Stub.secondID.uuidString.lowercased())/balances"])
        XCTAssertNotNil(reads.first?.value(forHTTPHeaderField: "Psu-User-Agent"))
        XCTAssertNil(reads.first?.value(forHTTPHeaderField: "Psu-Ip-Address"))
    }

    func testListsEveryPersonalAccountTypeUsingAReadableLabel() async throws {
        let cases = [("CACC", "Current account"), ("SVGS", "Savings account"), ("CARD", "Card account"),
                     ("CASH", "Cash account"), ("LOAN", "Loan account"), ("OTHR", "Other account"),
                     ("FUTURE", "Other account")]
        for (type, label) in cases {
            let stub = Stub()
            stub.secondAccountType = type
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
            XCTAssertEqual(consent.accounts.map(\.id), [Stub.firstID, Stub.secondID], type)
            XCTAssertTrue(consent.accounts.last?.label.hasPrefix(label) == true, type)
        }
    }

    func testDoesNotOfferBusinessAccountsOrAccountsWithoutAType() async throws {
        for (usage, type) in [("ORGA", "SVGS"), ("PRIV", " ")] {
            let stub = Stub()
            stub.secondAccountUsage = usage
            stub.secondAccountType = type
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
            XCTAssertEqual(consent.accounts.map(\.id), [Stub.firstID])
        }
    }

    func testWiderConsentOrConflictingAccountClosesIssuedSessionBeforeAnyBalanceRead() async throws {
        for widenScope in [true, false] {
            let stub = Stub()
            stub.widenScope = widenScope
            stub.conflictIdentity = !widenScope
            let pending = try await stub.api.beginAuthorization()
            let callback = try stub.callback(for: pending)

            do {
                _ = try await stub.api.authorize(callback: callback, pending: pending, currency: "EUR")
                XCTFail("Invalid consent must stop before selecting a bank balance.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, widenScope ? .consentNotVerified : .accountsNotVerified)
            }
            XCTAssertEqual(stub.requests.last?.httpMethod, "DELETE")
            XCTAssertTrue(stub.requests.last?.url?.path.hasSuffix(Stub.sessionID.uuidString.lowercased()) == true)
            XCTAssertFalse(stub.requests.contains { $0.url?.path.hasSuffix("/balances") == true })
        }
    }

    func testRejectsUnregisteredCallbackOrDuplicateStateBeforeExchangingCode() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()
        let correct = try stub.callback(for: pending)
        let wrongPath = try XCTUnwrap(URL(string: correct.absoluteString.replacingOccurrences(of: "oauth/callback", with: "oauth/other")))
        let repeated = try XCTUnwrap(URL(string: correct.absoluteString + "&state=duplicate"))

        for callback in [wrongPath, repeated] {
            do {
                _ = try await stub.api.authorize(callback: callback, pending: pending, currency: "EUR")
                XCTFail("A callback outside the pending authorization must not be exchanged.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .invalidCallback)
            }
        }
        XCTAssertEqual(stub.requests.count, 3)
    }

    func testExplicitNullAccessFlagCannotPassAsAnOmittedFlag() async throws {
        let stub = Stub()
        stub.currentTransactionsFlag = NSNull()
        let pending = try await stub.api.beginAuthorization()
        do {
            _ = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
            XCTFail("A malformed explicit scope cannot authorize a balance read.")
        } catch let error as RevolutAPIError {
            XCTAssertEqual(error, .invalidProviderResponse)
        }
        XCTAssertEqual(stub.requests.last?.httpMethod, "DELETE")
    }

    func testDoesNotUseBookedWrongCurrencyOrDuplicateEuroAvailableAmounts() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
        let account = try XCTUnwrap(consent.accounts.first)
        for balances in [
            [Stub.amount("EUR", "615", "CLBD"), Stub.amount("GBP", "650", "ITAV")],
            [Stub.amount("EUR", "615", "ITAV"), Stub.amount("EUR", "650", "ITAV")],
            [Stub.amount("EUR", "1.001", "ITAV")]
        ] {
            stub.balances = balances
            do {
                _ = try await stub.api.balance(for: account, sessionID: consent.id, currency: "EUR")
                XCTFail("A single exact available amount in EUR is required.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .availableBalanceNotVerified)
            }
        }
    }

    func testUnsupportedRequiredPSUHeadersStopBeforeBankAuthorization() async throws {
        let stub = Stub()
        stub.requiredHeaders = ["Psu-Ip-Address"]
        do {
            _ = try await stub.api.beginAuthorization()
            XCTFail("This client cannot provide the user's verified public IP address.")
        } catch let error as RevolutAPIError {
            XCTAssertEqual(error, .unsupportedPSUHeaders)
        }
        XCTAssertEqual(stub.requests.count, 2)
    }

    func testOnlyAnAcknowledgedCloseCountsAsSuccessful() async throws {
        let stub = Stub()
        stub.closeBody = [:]
        try await stub.api.close(sessionID: Stub.sessionID)
        for invalid in [["error": "failed"], ["message": "failed"], ["message": NSNull()]] {
            stub.closeBody = invalid
            do {
                try await stub.api.close(sessionID: Stub.sessionID)
                XCTFail("An unexpected response body cannot acknowledge session cleanup.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .sessionCleanupUnconfirmed)
            }
        }
    }
}

@MainActor
private final class Stub {
    static let appID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!
    static let sessionID = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!
    static let firstID = UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-cccccccccccc")!
    static let secondID = UUID(uuidString: "dddddddd-dddd-4ddd-8ddd-dddddddddddd")!
    static let otherID = UUID(uuidString: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee")!
    static let now = Date(timeIntervalSince1970: 0)
    static let nativeRedirect = "xax-cryptosavingstracker-revolut://oauth/callback"
    static let loopbackRedirect = "https://localhost:8766/revolut/callback"

    var requests: [URLRequest] = []
    var redirects = [loopbackRedirect, nativeRedirect]
    var requiredHeaders = ["psu-user-agent"]
    var widenScope = false
    var conflictIdentity = false
    var currentTransactionsFlag: Any?
    var balances = [amount("GBP", "999", "ITAV"), amount("EUR", "652.3700", "ITAV")]
    var closeBody: [String: Any] = ["message": "OK"]
    var secondAccountType = "CACC"
    var secondAccountUsage = "PRIV"

    var api: RevolutAPI {
        RevolutAPI(appID: Self.appID, sign: { _ in Data([1, 2, 3]) }, now: { Self.now }, send: send)
    }

    static func amount(_ currency: String, _ value: String, _ type: String) -> [String: Any] {
        ["balance_type": type, "balance_amount": ["currency": currency, "amount": value]]
    }

    func authorizationBody() throws -> [String: Any] {
        let request = try XCTUnwrap(requests.first { $0.url?.path == "/auth" })
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    func callback(for pending: RevolutAuthorization) throws -> URL {
        let state = try XCTUnwrap(try authorizationBody()["state"] as? String)
        var destination = try XCTUnwrap(URLComponents(url: pending.redirectURL, resolvingAgainstBaseURL: false))
        destination.queryItems = [URLQueryItem(name: "code", value: "sample-code"), URLQueryItem(name: "state", value: state)]
        return try XCTUnwrap(destination.url)
    }

    static func decodedJWTPart(_ part: Substring) throws -> [String: Any] {
        var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let decoded = try XCTUnwrap(Data(base64Encoded: base64))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: decoded) as? [String: Any])
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let bank = ["name": "Revolut", "country": "CY"]
        let sessionPath = "/sessions/\(Self.sessionID.uuidString.lowercased())"
        let expiry = "1970-01-01T00:50:00.000+00:00"
        let body: [String: Any]
        switch (request.httpMethod, url.path) {
        case ("GET", "/application"):
            body = ["kid": Self.appID.uuidString.lowercased(), "environment": "PRODUCTION", "active": true,
                    "countries": ["CY"], "services": ["AIS"], "redirect_urls": redirects]
        case ("GET", "/aspsps"):
            body = ["aspsps": [["name": "Revolut", "country": "CY", "psu_types": ["personal"],
                                "maximum_consent_validity": 3600, "required_psu_headers": requiredHeaders]]]
        case ("POST", "/auth"):
            body = ["url": "https://auth.enablebanking.com/start"]
        case ("POST", "/sessions"):
            body = ["session_id": Self.sessionID.uuidString.lowercased(), "psu_type": "personal", "aspsp": bank,
                    "access": ["valid_until": expiry, "balances": true, "transactions": widenScope],
                    "accounts": [
                        account(Self.firstID, identity: "primary-one", currency: "EUR", number: ["iban": "CY00123400001111"]),
                        account(Self.secondID, identity: "primary-two", currency: "XXX",
                                number: ["other": ["identification": "LOCAL00002222"]],
                                type: secondAccountType, usage: secondAccountUsage),
                        account(Self.otherID, identity: "primary-other", currency: "GBP", number: [:])
                    ]]
        case ("GET", sessionPath):
            var currentAccess: [String: Any] = ["valid_until": expiry]
            currentAccess["transactions"] = currentTransactionsFlag
            body = ["status": "AUTHORIZED", "psu_type": "personal", "aspsp": bank,
                    "access": currentAccess,
                    "accounts": [Self.otherID, Self.secondID, Self.firstID].map { $0.uuidString.lowercased() },
                    "accounts_data": [alias(Self.otherID, "primary-other"), alias(Self.secondID, "primary-two"),
                                      alias(Self.firstID, conflictIdentity ? "changed" : "primary-one")]]
        case ("DELETE", sessionPath):
            body = closeBody
        case ("GET", let path) where path.hasSuffix("/balances"):
            body = ["balances": balances]
        default:
            throw URLError(.unsupportedURL)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: body), response)
    }

    private func alias(_ uid: UUID, _ identity: String) -> [String: String] {
        ["uid": uid.uuidString.lowercased(), "identification_hash": identity]
    }

    private func account(_ uid: UUID, identity: String, currency: String, number: [String: Any],
                         type: String = "CACC", usage: String = "PRIV") -> [String: Any] {
        ["uid": uid.uuidString.lowercased(), "identification_hash": identity, "currency": currency,
         "usage": usage, "cash_account_type": type, "account_id": number]
    }
}
