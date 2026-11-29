import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutAPITests: XCTestCase {
    private typealias Stub = RevolutProviderFixture

    func testAppClientInATestProcessCannotSignOrSendLiveBankRequests() async {
        let unusableKey = RevolutCredential(appID: UUID(), pem: Data())
        do {
            _ = try await RevolutAPI(credential: unusableKey).beginAuthorization()
            XCTFail("The app client should stop before signing a production request.")
        } catch {
            XCTAssertEqual(error as? RevolutAPIError, .providerUnavailable)
        }
    }

    func testTransportRejectsOversizedHeadersBeforeReadingAndStopsAtTheFirstExtraByte() async throws {
        enum UnexpectedRead: Error { case continued }
        for (header, bytes) in [(5, [UInt8]()), (-1, [1, 2, 3, 4, 5]), (2, [1, 2, 3, 4, 5])] {
            let body = AsyncThrowingStream<UInt8, Error> { output in
                for byte in bytes { output.yield(byte) }
                output.finish(throwing: UnexpectedRead.continued)
            }
            do {
                _ = try await RevolutAPI.readBody(body, expectedLength: Int64(header), limit: 4)
                XCTFail("An oversized response must be rejected.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .invalidProviderResponse)
            }
        }
    }

    func testTransportAcceptsExactlyTheResponseLimit() async throws {
        let body = AsyncStream<UInt8> { output in
            for byte: UInt8 in [1, 2, 3, 4] { output.yield(byte) }
            output.finish()
        }
        let data = try await RevolutAPI.readBody(body, expectedLength: -1, limit: 4)
        XCTAssertEqual(data, Data([1, 2, 3, 4]))
    }

    func testBeginsBalanceOnlyConsentWithRegisteredRedirectAndSignedRequests() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()

        XCTAssertEqual(pending.authorizationURL.absoluteString, "https://auth.enablebanking.com/start")
        XCTAssertEqual(pending.redirectURL.absoluteString, Stub.registeredRedirect)
        XCTAssertEqual(stub.requests.map(\.httpMethod), ["GET", "GET", "POST"])
        XCTAssertEqual(stub.requests.map { $0.url?.host }, Array(repeating: "api.enablebanking.com", count: 3))
        let directory = try XCTUnwrap(stub.requests[1].url?.query)
        XCTAssertTrue(directory.contains("country=CY"))
        XCTAssertTrue(directory.contains("psu_type=personal"))
        let body = try stub.authorizationBody()
        let access = try XCTUnwrap(body["access"] as? [String: Any])
        XCTAssertEqual(access["balances"] as? Bool, true)
        XCTAssertEqual(access["transactions"] as? Bool, false)
        XCTAssertEqual(body["redirect_url"] as? String, Stub.registeredRedirect)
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

    func testOnlyTheExactHTTPSRedirectInTheApplicationAllowlistCanStartConsent() async throws {
        let unregistered: [[String]] = [
            ["xax-cryptosavingstracker-revolut://oauth/callback"],
            ["https://localhost:8766/revolut/callback"],
            [Stub.registeredRedirect + "/"],
            []
        ]
        for redirects in unregistered {
            let stub = Stub()
            stub.redirects = redirects
            do {
                _ = try await stub.api.beginAuthorization()
                XCTFail("An unregistered HTTPS callback must stop before starting bank authorization.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .redirectNotRegistered)
                XCTAssertTrue(error.localizedDescription.contains(Stub.registeredRedirect))
                XCTAssertTrue(error.localizedDescription.contains("Edit"))
            }
            XCTAssertEqual(stub.requests.compactMap { $0.url?.path }, ["/application"])
        }
    }

    func testRequestsTheAdvertisedBankDurationAndUsesTheShorterIssuedConsent() async throws {
        let stub = Stub()
        stub.maximumConsentValidity = 7 * 24 * 60 * 60
        stub.issuedExpiry = "1970-01-03T00:00:00Z"
        let pending = try await stub.api.beginAuthorization()
        let access = try XCTUnwrap(try stub.authorizationBody()["access"] as? [String: Any])
        XCTAssertEqual(access["valid_until"] as? String, "1970-01-07T23:59:55Z")
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
        XCTAssertEqual(consent.expiresAt, Date(timeIntervalSince1970: 2 * 24 * 60 * 60))
    }

    func testRejectsUnusableConsentDurationsBeforeStartingTheBankFlow() async throws {
        for lifetime in [-1, 5, Int.max] {
            let stub = Stub()
            stub.maximumConsentValidity = lifetime
            do {
                _ = try await stub.api.beginAuthorization()
                XCTFail("An unusable maximum duration cannot authorize a bank session.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .invalidConsentValidity)
            }
            XCTAssertEqual(stub.requests.compactMap { $0.url?.path }, ["/application", "/aspsps"])
        }
    }

    func testSelectsOnlyVerifiedAccountsAndReadsOneExactEuroBalance() async throws {
        let stub = Stub()
        stub.secondAccountType = "SVGS"
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")

        XCTAssertEqual(consent.id, Stub.sessionID)
        XCTAssertEqual(consent.accounts.map(\.id), [Stub.firstID, Stub.secondID])
        XCTAssertEqual(consent.accounts.map(\.currency), ["EUR", "EUR"])
        let second = try XCTUnwrap(consent.accounts.last)
        XCTAssertTrue(second.label.contains("Savings account"))
        XCTAssertTrue(second.label.contains("2222"))
        XCTAssertFalse(second.label.contains("LOCAL00002222"))

        let result = try await stub.api.balance(for: second, sessionID: consent.id, currency: "EUR")
        XCTAssertEqual(result.minorUnits, 65_237)
        XCTAssertTrue(result.fundingQualified)
        XCTAssertEqual(result.observedAt, Stub.now)
        let reads = stub.requests.filter { $0.url?.path.hasSuffix("/balances") == true }
        XCTAssertEqual(reads.map { $0.url?.path }, ["/accounts/\(Stub.secondID.uuidString.lowercased())/balances"])
        XCTAssertNotNil(reads.first?.value(forHTTPHeaderField: "Psu-User-Agent"))
        XCTAssertNil(reads.first?.value(forHTTPHeaderField: "Psu-Ip-Address"))
    }

    func testOnlyCurrentAndSavingsAccountsCanBackAnAsset() async throws {
        for type in ["CACC", "SVGS", "CARD", "CASH", "LOAN", "OTHR", "FUTURE"] {
            let stub = Stub()
            stub.secondAccountType = type
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
            let selected = consent.accounts.first { $0.id == Stub.secondID }
            XCTAssertEqual(selected?.canBackAsset == true, ["CACC", "SVGS"].contains(type), type)
            XCTAssertTrue(consent.accounts.allSatisfy(\.canBackAsset))
        }
    }

    func testReadsOnlyTheSelectedHoldingWithItsCurrencyPrecision() async throws {
        let wholeUnits = Set(["CLP", "ISK", "JPY", "KRW", "VND"])
        for currency in RevolutCurrency.holdings.sorted() {
            let stub = Stub()
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: currency)
            XCTAssertEqual(Set(consent.accounts.map(\.currency)), [currency])
            XCTAssertEqual(consent.accounts.contains { $0.id == Stub.firstID }, currency == "EUR")
            XCTAssertEqual(consent.accounts.contains { $0.id == Stub.otherID }, currency == "GBP")
            let multi = try XCTUnwrap(consent.accounts.first { $0.id == Stub.secondID })
            XCTAssertTrue(multi.label.contains(currency))
            XCTAssertEqual(multi.deposit?.creditEvidence, .notReported)
            let value = wholeUnits.contains(currency) ? "652.0000" : "652.3700"
            stub.balances = [Stub.amount(currency, value, "ITAV"), Stub.amount(currency, "20", "CLBD"),
                             Stub.amount(currency == "EUR" ? "USD" : "EUR", "4999", "ITAV")]
            let cash = try await stub.api.balance(for: multi, sessionID: consent.id, currency: currency)
            XCTAssertEqual(cash.minorUnits, wholeUnits.contains(currency) ? 652 : 65_237, currency)
            XCTAssertTrue(cash.fundingQualified)
        }
    }

    func testBankAmountsMustBeExactSignedInt64MinorUnitsForTheHolding() async throws {
        for currency in ["JPY", "GBP"] {
            let stub = Stub()
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: currency)
            let selected = try XCTUnwrap(consent.accounts.first { $0.id == Stub.secondID })
            let whole = currency == "JPY"
            let limits: [(String, Int64)] = [
                (whole ? "9223372036854775807" : "92233720368547758.07", .max),
                (whole ? "-9223372036854775808" : "-92233720368547758.08", .min),
                ("0.00000", 0)
            ]
            for (text, units) in limits {
                stub.balances = [Stub.amount(currency, text, "ITAV")]
                let cash = try await stub.api.balance(for: selected, sessionID: consent.id, currency: currency)
                XCTAssertEqual(cash.minorUnits, units)
            }
            for invalid in ["1.001", " 1", "1\n", "+1", "1e2", ".5", "1,20", whole ? "9223372036854775808" : "92233720368547758.08"] {
                stub.balances = [Stub.amount(currency, invalid, "ITAV")]
                do {
                    _ = try await stub.api.balance(for: selected, sessionID: consent.id, currency: currency)
                    XCTFail("Invalid wire amount \(invalid.debugDescription) in \(currency)")
                } catch let error as RevolutAPIError {
                    XCTAssertEqual(error, .availableBalanceNotVerified)
                }
            }
        }
    }

    func testXXXConsentPinsTheHoldingAndRechecksCurrentMarketAndCreditMetadata() async throws {
        let stub = Stub()
        stub.secondCreditLimit = ["currency": "GBP", "amount": "0.00"]
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "GBP")
        let selected = try XCTUnwrap(consent.accounts.first { $0.id == Stub.secondID })
        XCTAssertEqual(selected.deposit?.creditEvidence, .explicitZero)
        let calls = stub.requests.count
        do {
            _ = try await stub.api.balance(for: selected, sessionID: consent.id, currency: "EUR")
            XCTFail("Another currency of the same multi-currency resource cannot replace the selected holding.")
        } catch let error as RevolutAPIError {
            XCTAssertEqual(error, .depositNotVerified)
        }
        XCTAssertEqual(stub.requests.count, calls)
        for limit in [["currency": "EUR", "amount": "0"], ["currency": "GBP", "amount": "100"]] {
            stub.currentSecondMetadata = ["credit_limit": limit]
            do {
                _ = try await stub.api.balance(for: selected, sessionID: consent.id, currency: "GBP")
                XCTFail("Ineligible updated credit metadata cannot prove positive funding.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .depositNotVerified)
            }
        }
        stub.currentSecondMetadata = [:]
        stub.sessionCountry = "GB"
        do {
            _ = try await stub.api.balance(for: selected, sessionID: consent.id, currency: "GBP")
            XCTFail("The CY deposit contract cannot qualify a different banking market.")
        } catch let error as RevolutAPIError {
            XCTAssertEqual(error, .consentNotVerified)
        }
        XCTAssertFalse(stub.requests.contains { $0.url?.path.hasSuffix("/balances") == true })
    }

    func testExistingSelectedEURLinkDecodesItsExplicitCreditEvidence() throws {
        let json = """
        {"id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","identity":"primary-one","currency":"EUR","label":"Current",
         "deposit":{"kind":"CACC","resourceCurrency":"XXX","creditEvidence":"explicitZeroEUR"}}
        """
        let previous = try JSONDecoder().decode(RevolutAccount.self, from: Data(json.utf8))
        XCTAssertTrue(previous.canBackAsset)
        XCTAssertEqual(previous.currency, "EUR")
        XCTAssertEqual(previous.deposit?.creditEvidence, .explicitZero)
    }

    func testSelectedGBPCurrentAccountWithUnreportedRoleAndCreditCanUseItsAvailableBalance() async throws {
        let stub = Stub()
        stub.onlySecondAccount = true
        stub.secondAccountCurrency = "GBP"
        stub.secondHolder = NSNull()
        stub.secondCreditLimit = NSNull()
        stub.balances = [Stub.amount("GBP", "652.37", "ITAV")]
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "GBP")

        XCTAssertEqual(consent.accounts.map(\.id), [Stub.secondID])
        let selected = try XCTUnwrap(consent.accounts.first)
        XCTAssertEqual(selected.deposit?.creditEvidence, .notReported)
        XCTAssertFalse(stub.requests.contains { $0.url?.path.hasSuffix("/balances") == true })

        let currentMetadata: [[String: Any]] = [[:], ["psu_status": NSNull(), "credit_limit": NSNull()]]
        for metadata in currentMetadata {
            stub.currentSecondMetadata = metadata
            let observation = try await stub.api.balance(for: selected, sessionID: consent.id, currency: "GBP")
            XCTAssertEqual(observation.minorUnits, 65_237)
            XCTAssertTrue(observation.fundingQualified)
            XCTAssertEqual(stub.requests.last?.url?.path, "/accounts/\(Stub.secondID.uuidString.lowercased())/balances")
        }
    }

    func testCreditEvidenceAndCurrencyDoNotInferQualifiedFundsFromAnUnknownFacility() async throws {
        let cases: [(Any?, RevolutDeposit.CreditEvidence?)] = [
            (nil, .notReported), (["currency": "EUR", "amount": "0.00"], .explicitZero),
            (NSNull(), .notReported), (["currency": "EUR", "amount": "1.00"], nil), (false, nil),
            (["currency": "EUR", "amount": "-1.00"], nil), (["currency": "GBP", "amount": "0"], nil),
            (["currency": "EUR", "amount": 0], nil), (["currency": "EUR", "amount": "broken"], nil),
        ]
        for (limit, expected) in cases {
            let stub = Stub()
            stub.secondCreditLimit = limit
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
            XCTAssertEqual(consent.accounts.first { $0.id == Stub.secondID }?.deposit?.creditEvidence, expected)
        }
    }

    func testLegacyAccountWithoutIssuedDepositEvidenceRequiresReconnectBeforeAnyNetworkRequest() async throws {
        let stub = Stub()
        let legacy = RevolutAccount(id: Stub.firstID, identity: "primary-one", currency: "EUR", label: "EUR")
        XCTAssertFalse(legacy.canBackAsset)
        do {
            _ = try await stub.api.balance(for: legacy, sessionID: Stub.sessionID, currency: "EUR")
            XCTFail("A legacy account requires a fresh consent.")
        } catch let error as RevolutAPIError { XCTAssertEqual(error, .depositNotVerified) }
        XCTAssertTrue(stub.requests.isEmpty)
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

    func testDelegatedAndJointAccountsCannotSupplyAnIndividualAssetsBalance() async throws {
        let ineligibleRoles: [Any] = ["Attorney", "Co-account Holder", "Unrecognized", false]
        for role in ineligibleRoles {
            let stub = Stub()
            stub.secondHolder = role
            let pending = try await stub.api.beginAuthorization()
            let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
            XCTAssertEqual(consent.accounts.map(\.id), [Stub.firstID])
            let account = try XCTUnwrap(consent.accounts.first)
            stub.currentFirstMetadata["psu_status"] = role
            do {
                _ = try await stub.api.balance(for: account, sessionID: consent.id, currency: "EUR")
                XCTFail("A delegated account cannot fund the owner's asset.")
            } catch let error as RevolutAPIError { XCTAssertEqual(error, .depositNotVerified) }
            XCTAssertFalse(stub.requests.contains { $0.url?.path.hasSuffix("/balances") == true })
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

    func testRejectsMismatchedCallbackOriginPathOrStateBeforeExchangingCode() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()
        let correct = try stub.callback(for: pending)
        let query = try XCTUnwrap(URLComponents(url: correct, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        let invalid = [
            "https://another.example.invalid" + pending.redirectURL.path + "?" + query,
            Stub.registeredRedirect + "/other?" + query,
            "xax-cryptosavingstracker-revolut://oauth/callback?" + query,
            Stub.registeredRedirect + "?code=sample-code&state=wrong",
            correct.absoluteString + "&state=duplicate",
            correct.absoluteString + "&code=second"
        ]

        for address in invalid {
            let callback = try XCTUnwrap(URL(string: address))
            do {
                _ = try await stub.api.authorize(callback: callback, pending: pending, currency: "EUR")
                XCTFail("A callback outside the pending authorization must not be exchanged.")
            } catch let error as RevolutAPIError {
                XCTAssertEqual(error, .invalidCallback)
            }
        }
        XCTAssertEqual(stub.requests.count, 3)
    }

    func testSessionIDIsRecordedBeforeValidationAndFailureClosesTheSession() async throws {
        struct StorageUnavailable: Error {}
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()
        var received: UUID?
        do {
            _ = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR") { id in
                received = id
                XCTAssertEqual(stub.requests.last?.url?.path, "/sessions")
                throw StorageUnavailable()
            }
            XCTFail("An unsaved session cannot proceed.")
        } catch is StorageUnavailable {}
        XCTAssertEqual(received, Stub.sessionID)
        XCTAssertEqual(stub.requests.last?.httpMethod, "DELETE")
        XCTAssertFalse(stub.requests.contains { $0.url?.path.hasSuffix("/balances") == true })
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

    func testAnExplicitHistoricalOrFutureReferenceDateCannotFundGoals() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
        let account = try XCTUnwrap(consent.accounts.first)
        var amount = Stub.amount("EUR", "65", "ITAV")
        for date in ["1969-12-31", "1970-01-02", "unknown"] {
            amount["reference_date"] = date
            stub.balances = [amount]
            do {
                _ = try await stub.api.balance(for: account, sessionID: consent.id, currency: "EUR")
                XCTFail("An explicitly dated balance must apply today.")
            } catch let error as RevolutAPIError { XCTAssertEqual(error, .availableBalanceNotVerified) }
        }
        amount["reference_date"] = "1970-01-01"
        stub.balances = [amount]
        let result = try await stub.api.balance(for: account, sessionID: consent.id, currency: "EUR")
        XCTAssertEqual(result.minorUnits, 6_500)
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

    func testBalanceResponseArrivingAfterTheCurrentSessionExpiryIsRejected() async throws {
        let stub = Stub()
        let pending = try await stub.api.beginAuthorization()
        let consent = try await stub.api.authorize(callback: stub.callback(for: pending), pending: pending, currency: "EUR")
        let account = try XCTUnwrap(consent.accounts.first)
        stub.currentExpiry = "1970-01-01T00:00:05Z"
        stub.balanceReceiptTime = Stub.now.addingTimeInterval(5)

        do {
            _ = try await stub.api.balance(for: account, sessionID: consent.id, currency: "EUR")
            XCTFail("A reply received after a shortened session expires cannot supply an observation.")
        } catch let error as RevolutAPIError {
            XCTAssertEqual(error, .consentNotVerified)
        }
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
final class RevolutProviderFixture {
    static let appID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!
    static let sessionID = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!
    static let firstID = UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-cccccccccccc")!
    static let secondID = UUID(uuidString: "dddddddd-dddd-4ddd-8ddd-dddddddddddd")!
    static let otherID = UUID(uuidString: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee")!
    static let now = Date(timeIntervalSince1970: 0)
    static let registeredRedirect = "https://lueurxax.github.io/revolut/callback.html"

    var onRequest: ((URLRequest) -> Void)?
    var beforeResponse: ((URLRequest) async -> Void)?
    var issuedExpiry = "1970-01-01T00:50:00.000+00:00"
    var requests: [URLRequest] = []
    var redirects = [registeredRedirect]
    var maximumConsentValidity = 3600
    var requiredHeaders = ["psu-user-agent"]
    var widenScope = false
    var conflictIdentity = false
    var currentTransactionsFlag: Any?
    var currentExpiry: String?
    var currentTime = RevolutProviderFixture.now
    var balanceReceiptTime: Date?
    var balances = [amount("GBP", "999", "ITAV"), amount("EUR", "652.3700", "ITAV")]
    var closeBody: [String: Any] = ["message": "OK"]
    var secondCreditLimit: Any?
    var secondHolder: Any?
    var currentFirstMetadata: [String: Any] = [:]
    var currentSecondMetadata: [String: Any] = [:]
    var sessionCountry = "CY"
    var onlySecondAccount = false
    var secondAccountCurrency = "XXX"
    var secondAccountType = "CACC"
    var secondAccountUsage = "PRIV"

    var api: RevolutAPI {
        RevolutAPI(appID: Self.appID, sign: { _ in Data([1, 2, 3]) }, now: { self.currentTime }, send: send)
    }

    static func amount(_ currency: String, _ value: String, _ type: String) -> [String: Any] {
        ["balance_type": type, "balance_amount": ["currency": currency, "amount": value]]
    }

    func authorizationBody() throws -> [String: Any] {
        let request = try XCTUnwrap(requests.last { $0.url?.path == "/auth" })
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
        onRequest?(request)
        let url = try XCTUnwrap(request.url)
        let bank = ["name": "Revolut", "country": sessionCountry]
        let sessionPath = "/sessions/\(Self.sessionID.uuidString.lowercased())"
        let expiry = issuedExpiry
        let body: [String: Any]
        switch (request.httpMethod, url.path) {
        case ("GET", "/application"):
            body = ["kid": Self.appID.uuidString.lowercased(), "environment": "PRODUCTION", "active": true,
                    "countries": ["CY"], "services": ["AIS"], "redirect_urls": redirects]
        case ("GET", "/aspsps"):
            body = ["aspsps": [["name": "Revolut", "country": "CY", "psu_types": ["personal"],
                                "maximum_consent_validity": maximumConsentValidity, "required_psu_headers": requiredHeaders]]]
        case ("POST", "/auth"):
            body = ["url": "https://auth.enablebanking.com/start"]
        case ("POST", "/sessions"):
            let second = account(Self.secondID, identity: "primary-two", currency: secondAccountCurrency,
                                 number: ["other": ["identification": "LOCAL00002222"]],
                                 type: secondAccountType, usage: secondAccountUsage)
            let accounts = onlySecondAccount ? [second] : [
                account(Self.firstID, identity: "primary-one", currency: "EUR", number: ["iban": "CY00123400001111"]),
                second,
                account(Self.otherID, identity: "primary-other", currency: "GBP", number: [:])
            ]
            body = ["session_id": Self.sessionID.uuidString.lowercased(), "psu_type": "personal", "aspsp": bank,
                    "access": ["valid_until": expiry, "balances": true, "transactions": widenScope],
                    "accounts": accounts]
        case ("GET", sessionPath):
            var currentAccess: [String: Any] = ["valid_until": currentExpiry ?? expiry]
            currentAccess["transactions"] = currentTransactionsFlag
            let ids = onlySecondAccount ? [Self.secondID] : [Self.otherID, Self.secondID, Self.firstID]
            let second = alias(Self.secondID, "primary-two")
            let aliases = onlySecondAccount ? [second] : [alias(Self.otherID, "primary-other"), second,
                                                          alias(Self.firstID, conflictIdentity ? "changed" : "primary-one")]
            body = ["status": "AUTHORIZED", "psu_type": "personal", "aspsp": bank,
                    "access": currentAccess,
                    "accounts": ids.map { $0.uuidString.lowercased() }, "accounts_data": aliases]
        case ("DELETE", sessionPath):
            body = closeBody
        case ("GET", let path) where path.hasSuffix("/balances"):
            body = ["balances": balances]
            if let balanceReceiptTime { currentTime = balanceReceiptTime }
        default:
            throw URLError(.unsupportedURL)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        await beforeResponse?(request)
        return (try JSONSerialization.data(withJSONObject: body), response)
    }

    private func alias(_ uid: UUID, _ identity: String) -> [String: Any] {
        var record = uid == Self.firstID ? currentFirstMetadata : uid == Self.secondID ? currentSecondMetadata : [:]
        record["uid"] = uid.uuidString.lowercased()
        record["identification_hash"] = identity
        return record
    }

    private func account(_ uid: UUID, identity: String, currency: String, number: [String: Any],
                         type: String = "CACC", usage: String = "PRIV") -> [String: Any] {
        var record: [String: Any] = ["uid": uid.uuidString.lowercased(), "identification_hash": identity,
                                     "currency": currency, "usage": usage, "cash_account_type": type, "account_id": number]
        if uid == Self.secondID {
            record["credit_limit"] = secondCreditLimit
            record["psu_status"] = secondHolder
        }
        return record
    }
}
