#if REVOLUT_SANDBOX
import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutSandboxClientTests: XCTestCase {
    private let iso = "GBP"

    func testHumanMoneyPreservesPenceAndRejectsNonzeroFractionBeyondPence() throws {
        let ru = Locale(identifier: "ru_RU")
        XCTAssertEqual(try RevolutWireMoney.fromEntry("652,3700", currency: iso, locale: ru), .init(65_237, iso))
        XCTAssertThrowsError(try RevolutWireMoney.fromEntry("652,371", currency: iso, locale: ru))
        XCTAssertThrowsError(try RevolutWireMoney.fromEntry("1e3", currency: iso, locale: ru))
        XCTAssertThrowsError(try RevolutWireMoney.fromEntry("-1", currency: iso, locale: ru))
        XCTAssertThrowsError(try RevolutWireMoney.fromEntry("92233720368547758.08", currency: iso, locale: ru))
        XCTAssertEqual(try RevolutWireMoney.fromLegacy(1.005, currency: iso), .init(101, iso))
        XCTAssertThrowsError(try RevolutWireMoney.fromEntry("1", currency: "USD", locale: ru))
    }

    func testOnlyPinnedBuildEndpointCanReceiveCredentials() throws {
        let pin = String(repeating: "a", count: 64)
        XCTAssertNoThrow(try RevolutEndpoint(address: "https://127.0.0.1:\(RevolutEndpoint.approvedPort)", fingerprint: pin))
        for address in ["http://localhost:\(RevolutEndpoint.approvedPort)", "https://localhost:\(RevolutEndpoint.approvedPort == 8766 ? 8767 : 8766)", "https://revolut.com:\(RevolutEndpoint.approvedPort)",
                        "https://localhost:\(RevolutEndpoint.approvedPort)/callback", "https://name@localhost:\(RevolutEndpoint.approvedPort)", "https://localhost:\(RevolutEndpoint.approvedPort)?q=x"] {
            XCTAssertThrowsError(try RevolutEndpoint(address: address, fingerprint: pin))
        }
        XCTAssertThrowsError(try RevolutEndpoint(address: "https://127.0.0.1:\(RevolutEndpoint.approvedPort)", fingerprint: "unknown"))
    }

    func testDisplayDistinguishesVerifiedZeroStaleMismatchedAndExpired() throws {
        let state = try observation(balance: 0)
        try state.validate()
        XCTAssertEqual(state.display(revision: 6, currency: iso, canRead: true, now: 200).projection?.balance.units, 0)
        for value in [state.display(revision: 7, currency: iso, canRead: true, now: 200),
                      state.display(revision: 6, currency: iso, canRead: false, now: 200)] {
            XCTAssertNil(value.projection)
            XCTAssertEqual(value.staleBalance?.units, 0)
            XCTAssertEqual(value.observedAt, 100)
        }
        let expired = state.display(revision: 6, currency: iso, canRead: true, now: 300)
        XCTAssertNil(expired.projection); XCTAssertNil(expired.staleBalance); XCTAssertNil(expired.observedAt)
        XCTAssertNil(state.display(revision: 6, currency: "EUR", canRead: true, now: 200).staleBalance)
    }

    func testMissingFundedShareCannotBecomeAConfirmedZero() throws {
        let id = UUID().revolutKey
        var state = try observation(balance: 1_000, assignments: [id: .init(1_000, iso)])
        try state.validate()
        state.projection = .init(balance: .init(1_000, iso), free: .init(0, iso), shortfall: .init(0, iso), funded: [:])
        XCTAssertThrowsError(try state.validate())
        state.projection = .init(balance: .init(1_000, iso), free: .init(0, iso), shortfall: .init(0, iso),
                                 funded: [id: .init(1_000, "EUR")])
        XCTAssertThrowsError(try state.validate())
    }

    func testAllocateAllCarriesExactDisplayedNativeAmountAndOriginalSplitRevision() throws {
        let goal = UUID()
        let snapshot = try observation(balance: 65_237, free: 15_237, assignments: [goal.revolutKey: .init(30_000, iso)])
        var draft = RevolutAllocationDraft()
        draft.load(snapshot); try draft.addFree(to: goal, from: snapshot)
        XCTAssertEqual(draft.baseline?.splitRevision, 6)
        XCTAssertEqual(draft.allocateAllGoal, goal)
        XCTAssertEqual(try draft.amounts(iso, locale: Locale(identifier: "en_GB"))[goal.revolutKey], .init(45_237, iso))
        XCTAssertThrowsError(try draft.addFree(to: goal, from: snapshot))
    }

    func testMonthTrackingAllocatesOneIDPerTransitionAndRecoversAnInterruptedIntent() throws {
        let asset = UUID(), goal = UUID()
        var cache = RevolutReplica()
        cache.confirmedCursor = 34
        func command(_ active: Bool) -> RevolutCommand {
            .trackMonth(assetID: asset, month: "2026-12", timeZone: "UTC", goals: active ? [goal] : [], epoch: 7)
        }
        var ids = Set<UUID>()
        for active in [true, false, true] {
            let submitted = try cache.enqueueAdmission(command(active))
            cache = try JSONDecoder().decode(RevolutReplica.self, from: JSONEncoder().encode(cache))
            let recovered = try cache.enqueueAdmission(command(active))
            XCTAssertEqual(recovered.operationID, submitted.operationID)
            XCTAssertEqual(recovered.payload, submitted.payload)
            XCTAssertNil(try cache.precedingMonthTransition(for: command(active)))
            XCTAssertEqual(try cache.precedingMonthTransition(for: command(!active))?.operationID, submitted.operationID)
            XCTAssertThrowsError(try cache.enqueueAdmission(command(!active)))
            XCTAssertTrue(ids.insert(submitted.operationID).inserted)
            cache.queue.removeAll { $0.operationID == submitted.operationID }
        }
        XCTAssertEqual(cache.confirmedCursor, 34)
    }

    func testJournalAppliesContiguousPagesAcrossRestartAndRejectsPartialOrChangedReceipts() throws {
        let one = UUID(), two = UUID(), three = UUID()
        func page(_ entries: [(Int, UUID)], _ cursor: Int, _ through: Int, epoch: Int = 3) -> RevolutJournalPage {
            .init(status: "recovered", epoch: epoch, cursor: cursor, throughCursor: through,
                  hasMore: cursor < through, journal: entries.map { .init(cursor: $0.0, receiptID: $0.1) })
        }
        var cache = RevolutReplica()
        let first = page([(1, one), (2, two)], 2, 3)
        try cache.applyJournal(first, after: 0, through: nil, epoch: 3, forWriterRecovery: true)
        cache = try JSONDecoder().decode(RevolutReplica.self, from: JSONEncoder().encode(cache))
        XCTAssertEqual(cache.writerRecovery?.epoch, 3)
        XCTAssertEqual(cache.writerRecovery?.cursor, 2)
        try cache.applyJournal(first, after: 0, through: 3, epoch: 3)
        for invalid in [page([(3, one)], 3, 3), page([(3, three)], 3, 4),
                        page([(4, three)], 3, 3), page([], 3, 3), page([], 2, 3),
                        page([(3, three)], 3, 3, epoch: 4)] {
            XCTAssertThrowsError(try cache.applyJournal(invalid, after: 2, through: 3, epoch: 3))
            XCTAssertEqual(cache.confirmedCursor, 2)
            XCTAssertEqual(cache.receipts.count, 2)
        }
        XCTAssertThrowsError(try cache.applyJournal(page([(1, one), (2, three)], 2, 3), after: 0, through: 3, epoch: 3))
        try cache.applyJournal(page([(3, three)], 3, 3), after: 2, through: 3, epoch: 3, forWriterRecovery: true)
        try cache.applyJournal(page([], 3, 3), after: 3, through: 3, epoch: 3, forWriterRecovery: true)
        XCTAssertEqual(cache.writerRecovery?.cursor, 3)
        XCTAssertEqual(cache.receipts, [one.revolutKey: 1, two.revolutKey: 2, three.revolutKey: 3])
    }

    func testWriterAckRequiresThePersistedTerminalTokenForExactlyThisEpochAndHead() throws {
        for head in [0, 1] {
            let epoch = 7, token = UUID().uuidString.lowercased()
            let entries: [RevolutJournalPage.Entry] = head == 0 ? [] : [.init(cursor: 1, receiptID: UUID())]
            var page = RevolutJournalPage(status: "recovered", epoch: epoch, cursor: head, throughCursor: head,
                                          hasMore: false, journal: entries)
            var cache = RevolutReplica()
            try cache.applyJournal(page, after: 0, through: head, epoch: epoch, forWriterRecovery: true)
            XCTAssertThrowsError(try cache.acknowledgeRecovery(epoch: epoch, through: head))
            page.recoveryToken = token
            try cache.applyJournal(page, after: 0, through: head, epoch: epoch, forWriterRecovery: true)
            let restored = try JSONDecoder().decode(RevolutReplica.self, from: JSONEncoder().encode(cache))
            let ack = try restored.acknowledgeRecovery(epoch: epoch, through: head)
            XCTAssertEqual(ack.op, "acknowledgeRecovery")
            XCTAssertEqual(ack.epoch, epoch)
            XCTAssertEqual(ack.throughCursor, head)
            XCTAssertEqual(ack.recoveryToken, token)
            XCTAssertThrowsError(try restored.acknowledgeRecovery(epoch: epoch+2, through: head))
            XCTAssertThrowsError(try restored.acknowledgeRecovery(epoch: epoch, through: head+1))
        }
    }

    func testRestartDecryptsOneImmutablePendingRequestAndCursorBoundToDevice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("replica")
        let endpoint = try RevolutEndpoint(address: "https://localhost:\(RevolutEndpoint.approvedPort)", fingerprint: String(repeating: "c", count: 64))
        let credential = RevolutCredential(token: "fixture", deviceID: "device-1", endpoint: endpoint, cacheKey: Data(repeating: 5, count: 32))
        var cache = RevolutReplica()
        let asset = UUID(), opID = UUID(), goal = UUID()
        var cmd = RevolutCommand(op: "save", assetID: asset, currency: iso, epoch: 8, operationID: opID)
        cmd.assignments = [goal.revolutKey: .init(65_237, iso)]
        let wire = try cache.enqueue(cmd).payload
        cache.confirmedCursor = 12; cache.receipts["receipt"] = 12
        try RevolutSecureStorage.write(cache, for: credential, to: path)
        let cipher = try Data(contentsOf: path)
        XCTAssertNil(cipher.range(of: Data("65237".utf8)))
        var reopened = try RevolutSecureStorage.read(for: credential, from: path)
        XCTAssertEqual(try reopened.enqueue(cmd).payload, wire)
        XCTAssertEqual(reopened.queue.count, 1)
        XCTAssertEqual(reopened.receipts["receipt"], reopened.confirmedCursor)
        cmd.assignments = [goal.revolutKey: .init(65_236, iso)]
        XCTAssertThrowsError(try reopened.enqueue(cmd))
        let other = RevolutCredential(token: "fixture", deviceID: "device-2", endpoint: endpoint, cacheKey: credential.cacheKey)
        XCTAssertThrowsError(try RevolutSecureStorage.read(for: other, from: path))
        var damaged = cipher; damaged[damaged.startIndex] ^= 1; try damaged.write(to: path)
        XCTAssertThrowsError(try RevolutSecureStorage.read(for: credential, from: path))
    }

    private func observation(balance: Int64, free: Int64 = 0, assignments: [String: RevolutWireMoney] = [:]) throws -> RevolutWireAsset {
        let money: (Int64) -> RevolutWireMoney = { .init($0, "GBP") }
        return RevolutWireAsset(assetID: UUID(), currency: iso, phase: "active", sessionGeneration: 2,
            bindingGeneration: 3, accessRevision: 4, splitRevision: 6, snapshotRevision: 9,
            assignments: assignments, reserves: [:], projection: .init(balance: money(balance), free: money(free),
                shortfall: money(0), funded: assignments), observedAt: 100, expiresAt: 300)
    }
}
#endif
