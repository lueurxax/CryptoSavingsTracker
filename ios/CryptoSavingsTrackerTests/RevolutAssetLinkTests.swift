import CloudKit
import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct RevolutAssetLinkTests {
    @Test("Revolut is available for its supported fiat holdings")
    func onlyManualSupportedAssetsCanConnect() {
        #expect(RevolutAssetLink.supports(currency: "eur", isManuallyTracked: true))
        #expect(RevolutAssetLink.supports(currency: "GBP", isManuallyTracked: true))
        #expect(!RevolutAssetLink.supports(currency: "XXX", isManuallyTracked: true))
        #expect(!RevolutAssetLink.supports(currency: "BTC", isManuallyTracked: true))
        #expect(!RevolutAssetLink.supports(currency: "EUR", isManuallyTracked: false))
    }

    @Test("Bank balance view preserves EUR cents, including zero and negative balances")
    func rawBalanceUsesExactCents() {
        #expect(RevolutCurrency.decimal(65_237, currency: "EUR") == Decimal(string: "652.37"))
        #expect(RevolutCurrency.decimal(0, currency: "EUR") == .zero)
        #expect(RevolutCurrency.decimal(-125, currency: "EUR") == Decimal(string: "-1.25"))
    }

    @Test("A local link only owns the matching device and CloudKit generation")
    func checksSourceBeforePublishingBankBalance() throws {
        let assetID = UUID()
        let sourceID = UUID()
        let generation = UUID()
        let account = RevolutAccount(id: UUID(), identity: "primary", currency: "EUR", label: "EUR")
        let link = RevolutAssetLink(assetID: assetID, appID: UUID(), sessionID: UUID(), expiresAt: .distantFuture,
                                    account: account, cloudGeneration: generation)
        let current = RevolutCloudBalance(assetID: assetID, sourceID: sourceID, sourceLabel: "iPhone", generation: generation, currency: "EUR",
                                          minorUnits: 0, observedAt: .now, consentExpiresAt: .distantFuture)
        #expect(link.owns(current, deviceID: sourceID))
        #expect(!link.owns(current, deviceID: UUID()))
        #expect(!link.owns(nil, deviceID: sourceID))

        let previous = RevolutCloudBalance(assetID: assetID, sourceID: sourceID, sourceLabel: "iPhone", generation: UUID(), currency: "EUR",
                                           minorUnits: 0, observedAt: .now, consentExpiresAt: .distantFuture)
        #expect(!link.owns(previous, deviceID: sourceID))

        let persisted = try JSONSerialization.jsonObject(with: JSONEncoder().encode(link)) as! [String: Any]
        let legacy = persisted.filter { $0.key != "cloudGeneration" }
        let restored = try JSONDecoder().decode(RevolutAssetLink.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(restored.cloudGeneration == nil)
        #expect(!restored.owns(current, deviceID: sourceID))
    }
}

@Suite(.serialized) @MainActor
struct RevolutBalanceFlowRecoveryTests {
    private let bank = RevolutProviderFixture()
    private let backend = RevolutMemoryCloudDatabase()
    private let assetID = UUID()

    init() throws {
        TestKeychain.items = [:]
        TestKeychain.failReceiptWrites = false
        bank.currentTime = Date()
        bank.issuedExpiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(1800))
        try TestKeychain.save(RevolutCredential(appID: RevolutProviderFixture.appID, pem: Data(), cloudOwner: "owner"),
                              for: .credential)
    }

    @Test("Closing a live link revokes the provider during an iCloud outage and resumes cloud-only cleanup after restart")
    func disconnectWhileCloudUnavailable() async throws {
        let flow = makeFlow()
        try await connect(flow)
        #expect(flow.canReadBank)
        backend.available = false
        await flow.disconnect()
        #expect(flow.link?.disconnectState == .sessionClosed)
        #expect(!flow.canReadBank)
        #expect(flow.needsManualRevocation)
        #expect(bank.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
        #expect(try RevolutAssetBalanceFlow.localManagementAssetID(store: TestKeychain.self) == assetID)

        backend.available = true
        let recovered = makeFlow()
        recovered.load()
        await recovered.disconnect()
        #expect(recovered.link == nil)
        #expect(try await backend.store.read(assetID: assetID) == nil)
        #expect(bank.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }

    @Test("Release succeeds independently of provider failure, then confirmed local removal works without iCloud")
    func localRemovalWhileOffline() async throws {
        let flow = makeFlow()
        try await connect(flow)
        bank.closeBody = ["message": "UNKNOWN"]
        await flow.disconnect()
        #expect(flow.link?.disconnectState == .started)
        #expect(try await backend.store.read(assetID: assetID) == nil)
        #expect(flow.needsManualRevocation)
        backend.available = false
        await flow.disconnect(onlyOnDevice: true)
        #expect(flow.link == nil)
        #expect(bank.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }

    @Test("Expired local access still revokes the provider session and releases its CloudKit snapshot")
    func expiredDisconnect() async throws {
        var link = RevolutAssetLink(assetID: assetID, appID: RevolutProviderFixture.appID, sessionID: RevolutProviderFixture.sessionID,
                                    expiresAt: .distantPast,
                                    account: RevolutAccount(id: UUID(), identity: "fixture", currency: "EUR", label: "EUR"),
                                    cloudGeneration: UUID())
        link.cloudOwner = "owner"
        let deviceID = UUID()
        try TestKeychain.save(link, for: .link)
        try TestKeychain.save(deviceID, for: .sourceDevice)
        let snapshot = RevolutCloudBalance(assetID: assetID, sourceID: deviceID, sourceLabel: "iPhone",
                                           generation: try #require(link.cloudGeneration), currency: "EUR", minorUnits: 123,
                                           observedAt: link.expiresAt.addingTimeInterval(-60), consentExpiresAt: link.expiresAt)
        try await backend.store.claim(snapshot, replacing: nil, owner: "owner")
        let flow = makeFlow()
        flow.load()
        await flow.disconnect()
        #expect(flow.link == nil)
        #expect(try await backend.store.read(assetID: assetID) == nil)
        #expect(bank.requests.map(\.httpMethod) == ["DELETE"])
    }

    @Test("A pending GBP callback survives an iCloud notification only for the same owner", arguments: [false, true])
    func accountNotificationBeforeCallback(ownerChanged: Bool) async throws {
        let snapshot = RevolutCloudBalance(
            assetID: assetID, sourceID: UUID(), sourceLabel: "iPad", generation: UUID(), currency: "GBP",
            minorUnits: 0, observedAt: .now, consentExpiresAt: .distantFuture
        )
        try await backend.store.claim(snapshot, replacing: nil, owner: backend.owner)
        let flow = makeFlow()
        let callback = try await start(flow)
        if ownerChanged { backend.owner = "other" }
        flow.cloudAccountChanged()
        await flow.reloadCloud()

        #expect((flow.pending != nil) == !ownerChanged)
        await flow.authorize(with: callback, currency: "GBP")
        await flow.authorize(with: callback, currency: "GBP")
        let exchanges = bank.requests.filter { $0.httpMethod == "POST" && $0.url?.path == "/sessions" }
        #expect(exchanges.count == (ownerChanged ? 0 : 1))
        if ownerChanged {
            #expect(flow.consent == nil)
        } else {
            let consent = try #require(flow.consent)
            #expect(Set(consent.accounts.map(\.id)) == [RevolutProviderFixture.secondID, RevolutProviderFixture.otherID])
            #expect(consent.accounts.allSatisfy { $0.currency == "GBP" })
        }
        #expect(bank.requests.filter { $0.url?.path == "/auth" }.count == 1)
        #expect(flow.link == nil)
    }

    @Test("A late authorization after changing iCloud persists only a cleanup receipt and hides the accounts")
    func exchangeDuringAccountChange() async throws {
        let flow = makeFlow()
        let callback = try await start(flow)
        bank.onRequest = { request in
            if request.httpMethod == "POST", request.url?.path == "/sessions" {
                self.backend.owner = "other"
                flow.cloudAccountChanged()
            }
        }
        await flow.authorize(with: callback, currency: "EUR")
        #expect(flow.consent == nil)
        #expect(flow.hasInterruptedConsent)
        #expect(TestKeychain.exists(.pendingSession))
        #expect(bank.requests.allSatisfy { $0.url?.path.hasSuffix("/balances") == false })
        let afterRestart = makeFlow()
        afterRestart.load()
        #expect(afterRestart.hasInterruptedConsent)
        #expect(await afterRestart.abandon())
        #expect(!TestKeychain.exists(.pendingSession))
        #expect(bank.requests.last?.httpMethod == "DELETE")
    }

    @Test("An old account cannot become the source of another iCloud account without a new consent")
    func accountChangesAfterConnection() async throws {
        let flow = makeFlow()
        try await connect(flow)
        let reads = bank.requests.count
        backend.owner = "other"
        flow.cloudAccountChanged()
        await flow.reloadCloud()
        #expect(!flow.canReadBank)
        #expect(!flow.canActivateLocalSource)
        #expect(!flow.hasCredential)
        flow.chooseThisDevice()
        await flow.activateLocalSource()
        await flow.refresh()
        #expect(!flow.usingThisDevice)
        #expect(bank.requests.count == reads)
    }

    @Test("After disconnect choosing another account and confirming existing goals leaves EUR 150 from EUR 650")
    func rebindWithConfirmedGoals() async throws {
        let previous = makeFlow()
        try await connect(previous)
        let oldGeneration = try #require(previous.cloudBalance?.generation)
        await previous.disconnect()
        let released = try await backend.store.state(assetID: assetID)
        #expect(released.balance == nil)
        #expect(released.revision != nil)

        bank.balances = [RevolutProviderFixture.amount("EUR", "650.00", "ITAV")]
        let flow = makeFlow()
        let callback = try await start(flow)
        await flow.authorize(with: callback, currency: "EUR")
        let selected = try #require(flow.consent?.accounts.first { $0.id == RevolutProviderFixture.secondID })
        let assignments: [UUID: Int64] = [UUID(): 30_000, UUID(): 20_000]
        await flow.select(selected, initialAssignments: assignments)
        let confirmed = try #require(try await backend.store.read(assetID: assetID))
        #expect(flow.link?.account == selected)
        #expect(confirmed.generation != oldGeneration)
        #expect(confirmed.minorUnits == 65_000)
        #expect(confirmed.assignments == assignments)
        let projection = RevolutFundingProjection(balance: confirmed.minorUnits, reserve: 0,
                                                  assignments: try #require(confirmed.assignments))
        #expect(projection?.free == 15_000)
    }

    @Test("A rejected HTTPS callback ends the attempt before exchanging a session")
    func rejectedHTTPSCallback() async throws {
        let flow = makeFlow()
        let callback = try await start(flow)
        let invalid = try #require(URL(string: callback.absoluteString + "&state=duplicate"))
        await flow.authorize(with: invalid, currency: "EUR")
        #expect(flow.pending == nil)
        #expect(flow.problem == RevolutAPIError.invalidCallback.localizedDescription)
        await flow.authorize(with: callback, currency: "EUR")
        #expect(flow.consent == nil)
        #expect(!bank.requests.contains { $0.url?.path == "/sessions" })
    }

    @Test("Interrupted selection cannot close a newer session")
    func delayedCleanup() async throws {
        let flow = makeFlow()
        let callback = try await start(flow)
        await flow.authorize(with: callback, currency: "EUR")
        #expect(flow.consent != nil)
        let oldScreen = makeFlow()
        oldScreen.load()
        #expect(oldScreen.hasInterruptedConsent)
        #expect(await flow.abandon())
        let newerID = UUID()
        try TestKeychain.save(RevolutPendingSession(assetID: assetID, appID: RevolutProviderFixture.appID, sessionID: newerID),
                              for: .pendingSession)
        let calls = bank.requests.count
        #expect(await oldScreen.abandon())
        #expect(bank.requests.count == calls)
        #expect(try TestKeychain.load(RevolutPendingSession.self, for: .pendingSession)?.sessionID == newerID)
    }

    @Test("Settings disconnect waits for initial and replacement claims, while a CloudKit reader remains available",
          arguments: [false, true])
    func disconnectDuringClaim(replacing: Bool) async throws {
        if replacing {
            let previous = RevolutCloudBalance(assetID: assetID, sourceID: UUID(), sourceLabel: "Mac",
                                               generation: UUID(), currency: "EUR", minorUnits: 45, observedAt: .now,
                                               consentExpiresAt: .distantFuture)
            try await backend.store.claim(previous, replacing: nil, owner: "owner")
        }
        let source = makeFlow()
        let callback = try await start(source)
        await source.authorize(with: callback, currency: "EUR")
        let account = try #require(source.consent?.accounts.first)
        let wait = RevolutTestSuspension()
        backend.beforeSave = { await wait.pause() }
        let choosing = Task { await source.select(account) }
        await wait.untilPaused()

        let settings = makeFlow()
        settings.load()
        let disconnecting = Task { await settings.disconnect() }
        while !settings.isBusy { await Task.yield() }
        #expect(bank.requests.allSatisfy { $0.httpMethod != "DELETE" })
        let reader = makeFlow()
        await reader.reloadCloud()
        #expect(reader.cloudReady)
        #expect(reader.cloudBalance?.minorUnits == (replacing ? 45 : nil))
        wait.resume()
        await choosing.value
        await disconnecting.value
        #expect(settings.link == nil)
        #expect(!TestKeychain.exists(.link))
        #expect(try await backend.store.read(assetID: assetID) == nil)
        #expect(bank.requests.last?.httpMethod == "DELETE")
    }

    @Test("Two windows issue sequential bank reads even when the first balance response is slow")
    func overlappingRefresh() async throws {
        let first = makeFlow()
        try await connect(first)
        let second = makeFlow()
        second.load()
        let wait = RevolutTestSuspension()
        var subsequentReads = 0
        bank.balances = [RevolutProviderFixture.amount("EUR", "43", "ITAV")]
        bank.currentTime = bank.currentTime.addingTimeInterval(5)
        bank.beforeResponse = { request in
            guard request.url?.path.hasSuffix("/balances") == true else { return }
            subsequentReads += 1
            if subsequentReads == 1 { await wait.pause() }
        }
        bank.onRequest = { request in
            if request.url?.path.hasSuffix("/balances") == true, subsequentReads > 0 {
                self.bank.balances = [RevolutProviderFixture.amount("EUR", "72", "ITAV")]
                self.bank.currentTime = self.bank.currentTime.addingTimeInterval(5)
            }
        }
        let slow = Task { await first.refresh() }
        await wait.untilPaused()
        let fast = Task { await second.refresh() }
        while !second.isBusy { await Task.yield() }
        #expect(subsequentReads == 1)
        wait.resume()
        await slow.value
        await fast.value
        #expect(subsequentReads == 2)
        #expect(first.observation?.minorUnits == 4_300)
        #expect(second.observation?.minorUnits == 7_200)
        #expect(try await backend.store.read(assetID: assetID)?.minorUnits == 7_200)
    }

    @Test("A cleanup window cannot close a session after another window has linked it")
    func abandonDuringSelection() async throws {
        let source = makeFlow()
        let callback = try await start(source)
        await source.authorize(with: callback, currency: "EUR")
        let account = try #require(source.consent?.accounts.first)
        let settings = makeFlow()
        settings.load()
        #expect(settings.hasInterruptedConsent)
        let wait = RevolutTestSuspension()
        bank.beforeResponse = { request in
            if request.url?.path.hasSuffix("/balances") == true { await wait.pause() }
        }
        let selecting = Task { await source.select(account) }
        await wait.untilPaused()
        let abandoning = Task { await settings.abandon() }
        while !settings.isBusy { await Task.yield() }
        wait.resume()
        await selecting.value
        #expect(await abandoning.value)
        #expect(bank.requests.allSatisfy { $0.httpMethod != "DELETE" })
        #expect(try await backend.store.read(assetID: assetID)?.minorUnits == 65_237)
    }

    @Test("Failed Keychain persistence and provider close retain the known session until retry")
    func retryUnpersistedSession() async throws {
        let source = makeFlow()
        let callback = try await start(source)
        TestKeychain.failReceiptWrites = true
        bank.closeBody = ["message": "unconfirmed"]
        await source.authorize(with: callback, currency: "EUR")
        #expect(source.hasInterruptedConsent)
        #expect(source.needsManualRevocation)
        #expect(!TestKeychain.exists(.pendingSession))
        #expect(try RevolutAssetBalanceFlow.localManagementAssetID(store: TestKeychain.self) == assetID)
        #expect(throws: RevolutCredentialError.self) { try TestKeychain.removeUnusedCredential() }
        let recovery = makeFlow()
        recovery.load()
        #expect(recovery.hasInterruptedConsent)
        TestKeychain.failReceiptWrites = false
        await recovery.reloadCloud()
        #expect(try TestKeychain.load(RevolutPendingSession.self, for: .pendingSession)?.sessionID == RevolutProviderFixture.sessionID)
        // A different window may have already completed this receipt. Never delete its successor.
        #expect(!source.hasInterruptedConsent || source.needsManualRevocation)
        bank.closeBody = ["message": "OK"]
        #expect(await recovery.abandon())
        let unrelated = UUID()
        try TestKeychain.save(RevolutPendingSession(assetID: UUID(), appID: RevolutProviderFixture.appID, sessionID: unrelated),
                              for: .pendingSession)
        #expect(await source.abandon())
        #expect(try TestKeychain.load(RevolutPendingSession.self, for: .pendingSession)?.sessionID == unrelated)
        #expect(bank.requests.filter { $0.httpMethod == "DELETE" }.count == 2)
    }

    @Test("Disconnect after an unacknowledged claim fences a late server write across restart", arguments: [false, true])
    func lateCloudWriteAfterDisconnect(replacing: Bool) async throws {
        let previous = RevolutCloudBalance(assetID: assetID, sourceID: UUID(), sourceLabel: "Mac",
                                           generation: UUID(), currency: "EUR", minorUnits: 25, observedAt: .now, consentExpiresAt: .distantFuture)
        if replacing { try await backend.store.claim(previous, replacing: nil, owner: "owner") }
        let source = makeFlow()
        let callback = try await start(source)
        await source.authorize(with: callback, currency: "EUR")
        backend.deferNextWrite = true
        await source.select(try #require(source.consent?.accounts.first))
        #expect(source.link?.claimPending == true)
        let delayed = try #require(backend.delayedWrite)
        let recovered = makeFlow()
        recovered.load()
        await recovered.disconnect()
        #expect(recovered.link == nil)
        #expect(throws: (any Error).self) { try delayed() }
        #expect(try await backend.store.read(assetID: assetID) == (replacing ? previous : nil))
    }

    @Test("Another window cannot start a second bank consent while the first browser approval is pending")
    func singleAuthorizationAcrossWindows() async throws {
        let source = makeFlow()
        let callback = try await start(source)
        let other = makeFlow()
        other.load()
        await other.reloadCloud()
        other.chooseThisDevice()
        other.removeKey()
        #expect(TestKeychain.exists(.credential))
        await other.begin()
        #expect(other.pending == nil)
        #expect(bank.requests.filter { $0.url?.path == "/auth" }.count == 1)
        await source.authorize(with: callback, currency: "EUR")
        #expect(await source.abandon())
    }

    @Test("Confirmed new credit information removes goal capacity without creating a replacement balance")
    func bankReportsCreditAfterLink() async throws {
        let flow = makeFlow()
        try await connect(flow)
        let initial = try #require(try await backend.store.read(assetID: assetID))
        #expect(initial.fundingQualified)
        #expect(backend.record?["fundingQualified"] as? Int64 == 1)
        bank.currentFirstMetadata = ["credit_limit": ["amount": "500.00", "currency": "EUR"]]
        let reads = bank.requests.filter { $0.url?.path.hasSuffix("/balances") == true }.count
        await flow.refresh()
        let revoked = try #require(try await backend.store.read(assetID: assetID))
        #expect(!revoked.fundingQualified)
        #expect(revoked.minorUnits == initial.minorUnits)
        #expect(revoked.observedAt == initial.observedAt)
        #expect(backend.record?["fundingQualified"] == nil)
        #expect(bank.requests.filter { $0.url?.path.hasSuffix("/balances") == true }.count == reads)
    }

    @Test("Linking a manual asset preserves its already assigned amounts even when the bank balance is smaller")
    func seedExistingAssignments() async throws {
        let flow = makeFlow()
        let callback = try await start(flow)
        await flow.authorize(with: callback, currency: "EUR")
        let first = UUID(), second = UUID()
        let amounts: [UUID: Int64] = [first: 55_000, second: 20_000]
        await flow.select(try #require(flow.consent?.accounts.first), initialAssignments: amounts)
        let saved = try #require(try await backend.store.read(assetID: assetID))
        #expect(saved.minorUnits == 65_237)
        #expect(saved.assignments == amounts)
        #expect(flow.link?.initialAssignments == nil)
    }

    @Test("Retrying Cancel preserves a replacement session or generation", arguments: [false, true])
    func cancellingDraftAfterAnotherEditorReconnected(changeGeneration: Bool) async throws {
        let old = makeFlow()
        try await connect(old)
        let draft = try #require(old.localAssetLink)
        var replacement = RevolutAssetLink(assetID: assetID, appID: draft.appID,
                                          sessionID: changeGeneration ? draft.sessionID : UUID(),
                                          expiresAt: draft.expiresAt, account: draft.account,
                                          cloudGeneration: changeGeneration ? UUID() : draft.cloudGeneration)
        replacement.cloudOwner = draft.cloudOwner
        try TestKeychain.save(replacement, for: .link)
        #expect(await old.discardClaim(draft))
        #expect(await old.discardClaim(draft))
        let stored = try #require(try TestKeychain.load(RevolutAssetLink.self, for: .link))
        #expect(stored.cloudGeneration == replacement.cloudGeneration)
        #expect(stored.sessionID == replacement.sessionID)
        #expect(!bank.requests.contains { $0.httpMethod == "DELETE" })
    }

    @Test("Create and Edit use the selected currency account for ordinary goal allocations",
          arguments: [false, true], ["EUR", "GBP", "JPY", "GBP→EUR"])
    func linkedAssetFundsGoals(editExisting: Bool, currencyPair: String) async throws {
        let currency = currencyPair == "GBP→EUR" ? "GBP" : currencyPair
        let goalCurrency = currencyPair == "GBP→EUR" ? "EUR" : currency
        let now = Date()
        backend.date = now
        backend.emulateChangeTags = true
        bank.currentTime = now.addingTimeInterval(-1)
        let other = currency == "EUR" ? "GBP" : "EUR"
        let initialAmount = currency == "JPY" ? "652" : "652.37"
        let initialBalance = try #require(Double(initialAmount))
        let units = currency == "JPY" ? 1 : Int64(100)
        var available = RevolutProviderFixture.amount(currency, initialAmount, "ITAV")
        if currency == "GBP" {
            available["reference_date"] = "2026-11-20"
            bank.secondAccountCurrency = "GBP"
            bank.secondHolder = NSNull()
            bank.secondCreditLimit = NSNull()
        }
        let otherBalance = RevolutProviderFixture.amount(other, "9999.99", "ITAV")
        bank.balances = [available, otherBalance]
        let balances = makeAssetBalances(at: now)
        try await RevolutAssetBalances.$shared.withValue(balances) {
            let schema = PersistenceStackFactory.schema
            let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = container.mainContext
            let travel = Goal(name: "Travel", currency: goalCurrency, targetAmount: 1_000, deadline: .distantFuture)
            let laptop = Goal(name: "Laptop", currency: currency, targetAmount: 1_000, deadline: .distantFuture)
            let unrelated = Goal(name: "Other currency", currency: other, targetAmount: 1_000, deadline: .distantFuture)
            context.insert(travel)
            context.insert(laptop)
            context.insert(unrelated)
            try context.save()
            let service = DIContainer.shared.makeAssetMutationService(modelContext: context)
            let allocations = AllocationService(modelContext: context, bankBalances: balances)
            let assigned = [(goal: travel, amount: 300.0), (goal: laptop, amount: 200.0)]
            var manual: Asset?
            if editExisting {
                let existing = try await service.createAsset(currency: currency, address: nil, chainId: nil,
                                                             goal: travel, id: assetID, revolutBacked: false)
                context.insert(Transaction(amount: 800, asset: existing))
                try context.save()
                try allocations.updateAllocations(for: existing, newAllocations: assigned)
                manual = existing
            }
            let originalTransactions = try context.fetch(FetchDescriptor<Transaction>()).map(\.id)
            let flow = makeFlow()
            let callback = try await start(flow)
            #expect(flow.pending?.redirectURL == RevolutAPI.redirectURL)
            await flow.authorize(with: callback, currency: currency)
            let selected = try #require(flow.consent?.accounts.first { $0.id == RevolutProviderFixture.secondID })
            let seed = try manual.map { try service.revolutBindingAssignments(for: $0) }
            await flow.select(selected, initialAssignments: seed)
            #expect(flow.link?.account.id == selected.id)
            await balances.reload(assetID: assetID)
            #expect(balances.amount(for: assetID, currency: other) == nil)
            #expect(balances.assignments(for: assetID, currency: other) == nil)
            let asset: Asset
            if let manual {
                try await service.setRevolutBacked(true, for: manual)
                asset = manual
            } else {
                asset = try await service.createAsset(currency: currency, address: nil, chainId: nil, goal: travel,
                                                      id: assetID, revolutBacked: true)
                let initialGoal = await GoalCalculationService(modelContext: context).getCurrentTotalResult(for: travel)
                #expect(initialGoal.total == 0)
                #expect(initialGoal.error == nil)
                #expect(asset.getAllocatedValue(for: travel, totalAssetValue: initialBalance) == 0)
                let receipt = try #require(RevolutAllocationReceipt(asset, balances: balances))
                try await allocations.updateRevolutAllocations(for: asset, newAllocations: assigned, receipt: receipt)
            }
            #expect(asset.isRevolutBacked)
            #expect(try context.fetch(FetchDescriptor<Asset>()).map(\.id) == [assetID])
            #expect(asset.confirmedBalanceAmount == initialBalance)
            #expect(asset.revolutFundingProjection?.free == (currency == "JPY" ? 152 : 15_237))
            #expect(asset.getAllocatedValue(for: travel, totalAssetValue: initialBalance) == 300)
            #expect(asset.getAllocatedValue(for: laptop, totalAssetValue: initialBalance) == 200)
            let exchange = MockExchangeRateService()
            exchange.setRate(from: "GBP", to: "EUR", rate: 1.25)
            let goalValues = GoalCalculationService(exchangeRateService: exchange, tatumService: DIContainer.shared.tatumService)
            let initialValue = await goalValues.getCurrentTotalResult(for: travel)
            #expect(initialValue.total == (goalCurrency == currency ? 300 : 375))
            #expect(initialValue.error == nil)
            bank.currentTime = now
            available["balance_amount"] = ["currency": currency, "amount": "450.00"]
            bank.balances = [otherBalance, available]
            await flow.refresh()
            await balances.reload(assetID: assetID)
            #expect(asset.confirmedBalanceAmount == 450)
            #expect(asset.getAllocatedValue(for: travel, totalAssetValue: 450) == 270)
            #expect(asset.getAllocatedValue(for: laptop, totalAssetValue: 450) == 180)
            #expect(asset.revolutFundingProjection?.shortfall == 50 * units)
            #expect(asset.revolutFundingProjection?.free == 0)
            let refreshedValue = await goalValues.getCurrentTotalResult(for: travel)
            #expect(refreshedValue.total == (goalCurrency == currency ? 270 : 337.5))
            #expect(refreshedValue.error == nil)
            if goalCurrency != currency {
                let evidence = try #require(refreshedValue.financialInputEvidence)
                #expect(evidence.assetBalances.map(\.fundedMinorUnits) == [27_000])
                #expect(evidence.exchangeRates.map(\.consumedRate) == [Double(1.25).bitPattern])
                #expect(goalValues.financialInputEvidenceIsCurrent(evidence, for: travel))
                exchange.setRate(from: "GBP", to: "EUR", rate: 0)
                let invalidRateValue = await goalValues.getCurrentTotalResult(for: travel)
                #expect(invalidRateValue.error != nil)
                exchange.shouldFail = true
                let unavailableValue = await goalValues.getCurrentTotalResult(for: travel)
                #expect(unavailableValue.total == 0)
                #expect(unavailableValue.error != nil)
            }
            #expect(balances.assignments(for: assetID, currency: currency) == [travel.id: 300 * units, laptop.id: 200 * units])
            #expect(try context.fetch(FetchDescriptor<Transaction>()).map(\.id) == originalTransactions)
            #expect(!bank.requests.contains { $0.url?.path.contains("/transactions") == true })
        }
    }

    private func makeAssetBalances(at date: Date) -> RevolutAssetBalances {
        RevolutAssetBalances(now: { date }, commit: { snapshot, previous, proposed in
            try await backend.store.commitAllocations(
                assetID: snapshot.assetID, owner: backend.owner, sourceID: snapshot.sourceID,
                generation: snapshot.generation, observedAt: try #require(snapshot.observedAt),
                previous: previous, proposed: proposed, expectedChangeTag: snapshot.changeTag
            )
        }, read: { id in
            let state = try await backend.store.state(assetID: id)
            let device = try TestKeychain.load(UUID.self, for: .sourceDevice)
            let link = try TestKeychain.load(RevolutAssetLink.self, for: .link)
            let writer = link?.cloudOwner == state.owner && link?.owns(state.balance, deviceID: device) == true
            return (state.balance, writer, state.balance == nil && state.revision != nil)
        })
    }

    private func makeFlow() -> RevolutAssetBalanceFlow {
        RevolutAssetBalanceFlow(assetID: assetID, cloud: backend.store, store: TestKeychain.self, api: { _ in bank.api })
    }

    private func start(_ flow: RevolutAssetBalanceFlow) async throws -> URL {
        flow.load()
        await flow.reloadCloud()
        flow.chooseThisDevice()
        await flow.begin()
        return try bank.callback(for: #require(flow.pending))
    }

    private func connect(_ flow: RevolutAssetBalanceFlow) async throws {
        let callback = try await start(flow)
        await flow.authorize(with: callback, currency: "EUR")
        let account = try #require(flow.consent?.accounts.first)
        await flow.select(account)
        #expect(flow.link != nil)
        #expect(flow.observation?.minorUnits == 65_237)
    }
}

@MainActor
private enum TestKeychain: RevolutStoring {
    static var items: [RevolutLocalStore.Item: Data] = [:]
    static var failReceiptWrites = false

    static func exists(_ item: RevolutLocalStore.Item) -> Bool { items[item] != nil }

    static func load<T: Decodable>(_ type: T.Type, for item: RevolutLocalStore.Item) throws -> T? {
        try items[item].map { try JSONDecoder().decode(type, from: $0) }
    }

    static func save<T: Encodable>(_ value: T, for item: RevolutLocalStore.Item) throws {
        if item == .pendingSession, failReceiptWrites { throw RevolutCredentialError.storageUnavailable }
        items[item] = try JSONEncoder().encode(value)
    }

    static func remove(_ item: RevolutLocalStore.Item) { items[item] = nil }
}


@MainActor
final class RevolutTestSuspension {
    private var suspended: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { continuation in
            suspended = continuation
            observer?.resume()
            observer = nil
        }
    }

    func untilPaused() async {
        if suspended == nil { await withCheckedContinuation { observer = $0 } }
    }

    func resume() {
        suspended?.resume()
        suspended = nil
    }
}
