#if REVOLUT_SANDBOX
import CloudKit
import CryptoKit
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutDisclosureIntegrationTests: XCTestCase {
    private let bankNote = "bank-account-A7b-652.37-407.73-244.64"
    private let date = Date(timeIntervalSince1970: 1_795_456_321)
    private let namespace = FamilyShareNamespaceID(ownerID: "a7b-owner", shareID: "a7b-family")

    private func owner(currency: String = "EUR") throws -> (ModelContainer, Asset, Goal, Goal, Goal) {
        let schema = PersistenceStackFactory.schema
        let store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = store.mainContext
        let bank = Asset(currency: currency)
        let cash = Asset(currency: currency)
        let travel = Goal(name: "Private Travel", currency: currency, targetAmount: 800, deadline: .now)
        let emergency = Goal(name: "Private Emergency", currency: currency, targetAmount: 800, deadline: .now)
        let ordinary = Goal(name: "Ordinary Books", currency: currency, targetAmount: 100, deadline: .now)
        for goal in [travel, emergency, ordinary] {
            context.insert(goal)
            goal.completionSnapshotData = Data(bankNote.utf8)
        }
        context.insert(bank); context.insert(cash)
        for (asset, goal, amount) in [(bank, travel, 500.0), (bank, emergency, 300.0), (cash, ordinary, 17.25)] {
            context.insert(AssetAllocation(asset: asset, goal: goal, amount: amount))
        }
        try context.save()
        return (store, bank, travel, emergency, ordinary)
    }

    private func legacy(_ goals: [Goal]) -> FamilyShareProjectionPayload {
        let values = [407.73, 244.64, 652.37]
        let children = goals.enumerated().map { index, goal in
            FamilyShareProjectedGoalPayload(
                id: goal.id.uuidString, namespaceID: namespace, ownerID: namespace.ownerID, ownerDisplayName: bankNote,
                goalID: goal.id.uuidString, goalName: bankNote, goalEmoji: nil, currency: goal.currency,
                targetAmount: 800, currentAmount: Decimal(values[index]), progressRatio: values[index] / 800,
                deadline: date, goalStatusRawValue: "active", forecastStateRawValue: bankNote, freshnessStateRawValue: "active",
                lastUpdatedAt: date, summaryCopy: bankNote, sortIndex: index
            )
        }
        return FamilyShareProjectionPayload(namespaceID: namespace, ownerDisplayName: bankNote, schemaVersion: 2,
            projectionVersion: 41, activeProjectionVersion: 41, freshnessStateRawValue: "active", lifecycleStateRawValue: "sharedActive",
            publishedAt: date, lastReconciledAt: date, lastRefreshAttemptAt: date, lastRefreshErrorCode: bankNote,
            lastRefreshErrorMessage: bankNote, summaryTitle: bankNote, summaryCopy: bankNote, participantCount: 1,
            pendingParticipantCount: 0, revokedParticipantCount: 0, goals: children, ownerSections: [],
            rateSnapshotTimestamp: date, projectionServerTimestamp: date, contentHash: bankNote)
    }

    private func assertClean(_ bytes: Data, _ privateGoals: [Goal], file: StaticString = #filePath, line: UInt = #line) {
        let body = String(decoding: bytes, as: UTF8.self).lowercased()
        let tokens = [bankNote, Data(bankNote.utf8).base64EncodedString(), "652.37", "407.73", "244.64",
                      "0.5096625", "0.3058", "1795456321000"] + privateGoals.flatMap { [$0.name, $0.id.uuidString] }
        for token in tokens { XCTAssertFalse(body.contains(token.lowercased()), "Found \(token)", file: file, line: line) }
    }

    func testA7bEuroLegacyCacheAndPublishedShareRetry() throws { try exerciseFamily(currency: "EUR") }
    func testA7bPoundLegacyCacheAndPublishedShareRetry() throws { try exerciseFamily(currency: "GBP") }

    private func exerciseFamily(currency: String) throws {
        let (store, bank, travel, emergency, ordinary) = try owner(currency: currency)
        let context = store.mainContext
        let goals = [travel, emergency, ordinary]
        let payload = legacy(goals)
        let raw = FamilyShareTestSeeder.makeSeed(for: .inviteeActive, namespaceID: namespace)
        let seed = FamilyShareSeededNamespaceState(ownerDisplayName: bankNote, ownerState: raw.ownerState,
                                                  inviteeState: raw.inviteeState, projectionPayload: payload)
        var legacyWriter = true
        var service = RevolutDisclosureIDs(assetIDs: [bank.id], goalIDs: [travel.id, emergency.id])
        func project(_ input: FamilyShareProjectionPayload) -> FamilyShareProjectionPayload {
            if legacyWriter { return input }
            guard let ids = try? RevolutBoundary.disclosureExclusions(in: context, service: service) else {
                XCTFail("Test owner markers unavailable")
                return RevolutBoundary.familyPayload(input, verifiedOrdinary: [])
            }
            return RevolutBoundary.familyPayload(input, verifiedOrdinary: RevolutBoundary.familySafeGoals(goals, excluding: ids))
        }
        let cache = FamilyShareNamespaceRegistry(factory: FamilyShareNamespaceStoreFactory(environment: .preview), project: project)
        try cache.seed(seed)
        let cacheContext = try cache.store(for: namespace).mainContext
        let cached = try cacheContext.fetch(FetchDescriptor<FamilySharedGoalCache>())
        XCTAssertTrue(cached.contains { $0.currentAmount == Decimal(407.73) })
        let dirtyRoot = try XCTUnwrap(cacheContext.fetch(FetchDescriptor<FamilySharedDatasetCache>()).first)
        dirtyRoot.summaryCopy = bankNote
        dirtyRoot.lastRefreshErrorMessage = bankNote
        try cacheContext.save()
        legacyWriter = false

        let cloud = DefaultFamilyShareCloudKitStore(environment: .preview)
        let root = cloud.rootRecord(for: payload)
        root["legacyBankData"] = Data(bankNote.utf8) as CKRecordValue
        let corruptChild = CKRecord(recordType: "FamilySharedGoalProjection",
                                    recordID: CKRecord.ID(recordName: "legacy-unidentified", zoneID: root.recordID.zoneID))
        let children = payload.goals.map { cloud.goalRecord(for: $0, rootRecordID: root.recordID) } + [corruptChild]
        for row in children { row["legacyBlob"] = Data(bankNote.utf8) as CKRecordValue }
        try RevolutBoundary.applyEnrollment(asset: bank, goals: [travel, emergency], currency: currency, splitRevision: 7,
                                             assignments: [travel.id: 50_000, emergency.id: 30_000])
        try context.save()
        RevolutBoundary.updateProjection(assetID: bank.id, currency: currency, splitRevision: 7, snapshotRevision: 8,
            expiresAt: .distantFuture, balance: 65_237, free: 0, shortfall: 14_763,
            funded: [travel.id: 40_773, emergency.id: 24_464], assignments: [travel.id: 50_000, emergency.id: 30_000])
        defer { RevolutBoundary.invalidateProjection(assetID: bank.id) }
        XCTAssertEqual(RevolutBoundary.share(for: travel), 40_773)
        XCTAssertEqual(RevolutBoundary.share(for: emergency), 24_464)
        let marker = try XCTUnwrap(store.schema.entities.first { $0.name == "RevolutEnrollmentMarker" })
        XCTAssertEqual(Set(marker.properties.map(\.name)), ["assetID", "goalID", "currency", "splitRevision", "trackingMonth", "monthLabel", "timeZoneID", "confirmedTargets"])
        let privateRows = try RevolutBoundary.markers(in: ModelContext(store))
        let targets = try XCTUnwrap(privateRows.first { $0.assetID == bank.id && $0.goalID == nil }?.confirmedTargets)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: targets), [travel.id.revolutKey: "50000", emergency.id.revolutKey: "30000"])
        XCTAssertTrue(privateRows.filter { $0.goalID != nil }.allSatisfy { $0.confirmedTargets == nil })
        XCTAssertEqual(try ModelContext(store).fetch(FetchDescriptor<AssetAllocation>()).map(\.amountValue).sorted(), [17.25, 300, 500])
        for iteration in 0...1 {
            if iteration == 1 {
                RevolutBoundary.invalidateProjection(assetID: bank.id)
                service = RevolutDisclosureIDs(assetIDs: [], goalIDs: [])
            }
            let recovered = try XCTUnwrap(cache.seededState(for: namespace))
            let staged = try XCTUnwrap(recovered.projectionPayload)
            XCTAssertEqual(staged.goals.map(\.goalName), ["Ordinary Books"])
            XCTAssertEqual(staged.goals.map(\.currentAmount), [Decimal(string: "17.25")!])
            XCTAssertEqual(recovered.inviteeState?.goalCount, 1)
            XCTAssertNil(staged.rateSnapshotTimestamp)
            let ids = try RevolutBoundary.disclosureExclusions(in: context, service: service)
            let csv = try RevolutSandboxCSV.file(in: context, excluding: ids)
            defer { try? FileManager.default.removeItem(at: csv) }
            let csvBytes = try Data(contentsOf: csv)
            assertClean(csvBytes, [travel, emergency])
            let csvLines = String(decoding: csvBytes, as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }
            XCTAssertEqual(csvLines.count, 2)
            XCTAssertTrue(csvLines[1].hasSuffix(",\(ordinary.id.uuidString),\(currency),17.25"))
            assertClean(try JSONEncoder().encode(recovered), [travel, emergency])
            let result = try cloud.sandboxShareRecords(root: root, children: children, namespace: namespace, project: project)
            XCTAssertEqual(result.save.count, 2)
            XCTAssertEqual(result.delete.count, 3)
            XCTAssertTrue(result.delete.contains(corruptChild.recordID))
            let kept = try XCTUnwrap(result.save.last)
            XCTAssertEqual(kept["currentAmount"] as? String, "17.25")
            for record in result.save {
                let fields = record.allKeys().map { String(describing: record[$0]) }.joined(separator: " ")
                XCTAssertNil(record["legacyBankData"])
                XCTAssertNil(record["legacyBlob"])
                assertClean(Data(fields.utf8), [travel, emergency])
            }
            try cache.seed(seed)
        }
    }

    func testA7bEuroBridgeHandoffRechecksTrustMarkersAndOffline() async throws { try await exerciseBridge(currency: "EUR") }
    func testA7bPoundBridgeHandoffRechecksTrustMarkersAndOffline() async throws { try await exerciseBridge(currency: "GBP") }

    private func exerciseBridge(currency: String) async throws {
        let (store, bank, travel, emergency, ordinary) = try owner(currency: currency)
        let context = store.mainContext
        var service = RevolutDisclosureIDs(assetIDs: [], goalIDs: [])
        let export = LocalBridgeSnapshotExportService { try RevolutBoundary.disclosureExclusions(in: $0, service: service) }
        let old = try export.exportSnapshot(from: context)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try old.canonicalEncodingData().write(to: url)
        let signer = TestBridgePackageSigningService()
        let identity = try signer.identity(for: "a7b-peer")
        var peer = TrustedBridgeDevice(id: UUID(), displayName: "paired", fingerprint: identity.fingerprint,
            signingKeyID: identity.signingKeyID, publicKeyRepresentation: identity.publicKeyRepresentation, addedAt: .now, trustState: .active)
        peer.sandboxModelVersion = BridgeCapabilityManifest.current().appModelSchemaVersion
        let nonce = UUID()
        let agreement = P256.KeyAgreement.PrivateKey()
        let publicKey = agreement.publicKey.x963Representation
        let proof = RevolutBridgePeerProof(nonce: nonce, keyID: "a7b-peer", agreementKey: publicKey, signature: try signer.sign(
            RevolutBridgePeerProof.challenge(nonce, agreementKey: publicKey), keyID: identity.signingKeyID))
        let packageBuilder = LocalBridgeImportValidationService(snapshotExportService: export, capabilityManifest: .current(), signingService: signer)
        let oldSigned = try packageBuilder.makeSignedPackage(from: old, trustedDevice: peer)
        var online = true
        var sent: [Data] = []
        var challenge = nonce
        func send() async throws {
            try await RevolutBridgeHandoff.deliver(from: url, expectedKey: "a7b-peer", refresh: {
                guard online else { throw RevolutBoundary.Error.unavailable }
                return try RevolutBoundary.disclosureExclusions(in: context, service: service)
            }, recipient: { (try proof.verifiedDevice(challenge: challenge, trusted: [peer], using: LocalBridgeIdentityStore()), proof) },
            send: { packet in
                XCTAssertThrowsError(try packet.open(expected: nonce, using: P256.KeyAgreement.PrivateKey()))
                sent.append(try packet.open(expected: nonce, using: agreement))
            })
        }
        service = RevolutDisclosureIDs(assetIDs: [bank.id], goalIDs: [travel.id, emergency.id])
        do { try await send(); XCTFail("Older prepared file was sent") } catch {}
        try oldSigned.canonicalEncodingData().write(to: url)
        do { try await send(); XCTFail("Old signed transient workspace escaped enrolment") } catch {}
        let clean = try export.exportSnapshot(from: context)
        XCTAssertEqual(clean.goals.map(\.id), [ordinary.id])
        XCTAssertTrue(clean.goals.allSatisfy { $0.completionSnapshotData == nil })
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: clean.canonicalEncodingData()) as? [String: Any])
        json["legacyBlob"] = bankNote
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        online = false
        do { try await send(); XCTFail("Offline retry sent bytes") } catch {}
        online = true; peer.trustState = .revoked
        do { try await send(); XCTFail("Untrusted peer received bytes") } catch {}
        peer.trustState = .active; challenge = UUID()
        do { try await send(); XCTFail("Previous connection was reused") } catch {}
        challenge = nonce
        try await send()
        XCTAssertEqual(sent.count, 1)
        assertClean(try XCTUnwrap(sent.first), [travel, emergency])
        XCTAssertTrue(String(decoding: sent[0], as: UTF8.self).contains(ordinary.name))
        let cleanSigned = try packageBuilder.makeSignedPackage(from: clean, trustedDevice: peer)
        try cleanSigned.canonicalEncodingData().write(to: url)
        try await send()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let signed = try decoder.decode(SignedImportPackage.self, from: bridgeNormalizedCanonicalDecodingData(XCTUnwrap(sent.last)))
        // The canonical package carries a signing key ID. The import reviewer obtains
        // the actual public key from the local pairing record.
        let review = try packageBuilder.review(package: signed, trustedDevice: peer, currentSnapshot: clean)
        XCTAssertEqual(review.reviewSummaryDTO?.package.signatureStatus, .valid)
        XCTAssertEqual(sent.count, 2)
        assertClean(try XCTUnwrap(sent.last), [travel, emergency])
        let deliveredBeforeDetach = sent.count
        try RevolutBoundary.applyEnrollment(asset: bank, goals: [travel, emergency], currency: currency, splitRevision: 7)
        try context.save()
        service = RevolutDisclosureIDs(assetIDs: [], goalIDs: [])
        try old.canonicalEncodingData().write(to: url)
        do { try await send(); XCTFail("Detached holding escaped permanent markers") } catch {}
        XCTAssertEqual(sent.count, deliveredBeforeDetach)
    }

    func testDashboardUsesOneSignedNativeBalanceAndDistinguishesMissingAndZero() throws {
        let bank = UUID(), first = UUID(), second = UUID()
        let scope = RevolutPresentationScope(assetIDs: [bank], goalIDs: [first, second], catalogUnavailable: false)
        XCTAssertEqual(try XCTUnwrap(scope.portfolio(ordinary: 17.25, currency: "EUR", holdings: [bank: ("EUR", 65237)])), 669.62, accuracy: 0.0001)
        XCTAssertEqual(scope.portfolio(ordinary: 17.25, currency: "EUR", holdings: [bank: ("EUR", 0)]), 17.25)
        XCTAssertEqual(scope.portfolio(ordinary: 17.25, currency: "EUR", holdings: [bank: ("EUR", -100)]), 16.25)
        XCTAssertNil(scope.portfolio(ordinary: 17.25, currency: "EUR", holdings: [bank: ("GBP", 65237)]))
        XCTAssertNil(scope.portfolio(ordinary: 17.25, currency: "EUR", holdings: [bank: ("EUR", nil)]))
        XCTAssertNil(scope.portfolio(ordinary: 17.25, currency: "EUR", holdings: [:]))
    }

    func testLateMonthReferenceKeepsBankUnknownAndDoesNotSubstituteAnotherPeriod() throws {
        let (store, bank, travel, _, _) = try owner()
        let context = store.mainContext
        let goal = ExecutionGoalSnapshot(goalId: travel.id, goalName: travel.name, plannedAmount: 500,
                                         currency: "EUR", flexState: "flexible", isSkipped: false, isProtected: false)
        let close = CompletedExecution(monthLabel: "2025-12", completedAt: date, exchangeRatesSnapshot: [:], goalSnapshots: [goal], contributionSnapshots: [])
        context.insert(close)
        try RevolutBoundary.applyEnrollment(asset: bank, goals: [travel], currency: "EUR", splitRevision: 1)
        let reference = RevolutBoundary.ClosedMonthReference(assetID: bank.id, goalIDs: [travel.id],
                                                             currency: "EUR", splitRevision: 1, zone: "UTC")
        _ = try RevolutBoundary.stageMonthReferences([reference], month: "2026-01", in: context)
        try context.save()
        let before = try XCTUnwrap(PlanHistoryMonth.Snapshot(completion: close))
        XCTAssertTrue(before.unresolvedBankGoals.contains(travel.id))
        XCTAssertTrue(before.currencyTotals.isEmpty)
        XCTAssertTrue(before.hasUnavailableTotals)
        XCTAssertNil(before.bankReferences[travel.id])
        _ = try RevolutBoundary.stageMonthReferences([reference], month: "2025-12", in: context)
        try context.save()
        let later = try XCTUnwrap(PlanHistoryMonth.Snapshot(completion: close))
        XCTAssertEqual(later.bankReferences[travel.id]?.monthLabel, "2025-12")
        XCTAssertTrue(later.unresolvedBankGoals.isEmpty)
        XCTAssertTrue(later.currencyTotals.isEmpty)
    }

}
#endif
