#if REVOLUT_SANDBOX
import Foundation
import SwiftData

nonisolated extension RevolutWireState {
    func historicalEnrollment(previouslyConfirmed: [String: TimeInterval]? = nil) throws -> [String: TimeInterval]? {
        guard let dates = goalFirstEnrollmentAt else { return nil }
        let enrolled = Set(enrolledGoalIDs)
        for (key, date) in dates {
            guard let id = UUID(uuidString: key), key == id.revolutKey, enrolled.contains(id), date.isFinite, date >= 0
            else { throw RevolutClientError.invalidResponse }
        }
        // Retaining an earlier known enrollment is conservative if old service data
        // is repaired. A later timestamp cannot release an already protected period.
        return dates.merging((previouslyConfirmed ?? [:]).filter { dates[$0.key] != nil }, uniquingKeysWith: min)
    }
}

/// A late close ends strictly before the next local month. An early close includes
/// its accepted instant. A legacy period without a recorded zone uses the latest
/// possible month boundary, so travel cannot turn uncertain membership into proof.
nonisolated struct RevolutClosedPeriod: Codable, Sendable {
    let month: String
    let completedAt: TimeInterval
    let timeZone: String?

    func closedBeforeEnrollment(_ first: TimeInterval) -> Bool {
        let parts = month.split(separator: "-")
        guard first.isFinite, completedAt.isFinite, parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let number = Int(parts[1]), year > 0, (1...12).contains(number)
        else { return false }
        var calendar = Calendar(identifier: .gregorian)
        let zone = timeZone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: -12 * 3600)
        guard let zone else { return false }
        calendar.timeZone = zone
        guard let start = calendar.date(from: DateComponents(year: year, month: number, day: 1)),
              let next = calendar.date(byAdding: .month, value: 1, to: start) else { return false }
        return first > completedAt || first >= next.timeIntervalSince1970
    }

    @MainActor
    init(month: String, completedAt: Date, markers: [RevolutEnrollmentMarker]) {
        self.month = month
        self.completedAt = completedAt.timeIntervalSince1970
        let zones = Set(markers.filter { $0.monthLabel == month || $0.trackingMonth == month }.compactMap(\.timeZoneID))
        timeZone = zones.count == 1 ? zones.first : nil
    }
}

/// This descriptor is recomputed on every local admission pass, including after
/// awaits. A newly imported marker, a different completion, or changed goal set
/// invalidates the earlier authorization.
nonisolated struct RevolutClosedPeriodUndo: Codable, Sendable {
    struct Reference: Codable, Sendable {
        let assetID: UUID
        let currency: String
        let goalIDs: [UUID]
    }

    let recordID, completionID: UUID
    let period: RevolutClosedPeriod
    let goals: [String: String]
    let references: [Reference]

    @MainActor
    init(record: MonthlyExecutionRecord, markers: [RevolutEnrollmentMarker]) throws {
        guard let completion = record.completedExecution, completion.monthLabel == record.monthLabel,
              let bytes = completion.goalSnapshotsData,
              let frozen = try? JSONDecoder().decode([ExecutionGoalSnapshot].self, from: bytes),
              let stored = try? JSONDecoder().decode([UUID].self, from: record.trackedGoalIds),
              Set(stored) == Set(frozen.map(\.goalId)), Set(stored).count == frozen.count, stored.count == frozen.count
        else { throw RevolutBoundary.Error.incompleteHistory }
        recordID = record.id
        completionID = completion.id
        goals = Dictionary(uniqueKeysWithValues: frozen.map { ($0.goalId.revolutKey, $0.currency.uppercased()) })
        let ids = Set(stored)
        let relevant = markers.filter { $0.goalID.map(ids.contains) == true }
        period = RevolutClosedPeriod(month: record.monthLabel, completedAt: completion.completedAt, markers: relevant)
        let rows = relevant.filter { $0.monthLabel == record.monthLabel }
        var seen = Set<UUID>()
        references = try Dictionary(grouping: rows, by: \.assetID).map { assetID, rows in
            let currencies = Set(rows.map(\.currency))
            let goalIDs = Set(rows.compactMap(\.goalID))
            guard currencies.count == 1, let iso = currencies.first, RevolutWireMoney.supports(iso),
                  rows.allSatisfy({ row in frozen.contains { $0.goalId == row.goalID && $0.currency.uppercased() == iso } }),
                  seen.isDisjoint(with: goalIDs) else { throw RevolutBoundary.Error.incompleteHistory }
            seen.formUnion(goalIDs)
            return Reference(assetID: assetID, currency: iso, goalIDs: goalIDs.sorted { $0.revolutKey < $1.revolutKey })
        }.sorted { $0.assetID.revolutKey < $1.assetID.revolutKey }
    }

    @MainActor
    func authorize(epoch: Int, throughCursor: Int, previouslyConfirmed: [String: TimeInterval]? = nil,
                   state: () async throws -> RevolutWireState,
                   read: (UUID, String) async throws -> RevolutWireMonth) async throws {
        guard throughCursor >= 0 else { throw RevolutBoundary.Error.incompleteHistory }
        for ref in references {
            let receipt = try await read(ref.assetID, period.month)
            guard receipt.status == "closed", receipt.assetID == ref.assetID, receipt.month == period.month,
                  receipt.currency == ref.currency, let cursor = receipt.cursor, (0...throughCursor).contains(cursor),
                  let amounts = receipt.contributions else { throw RevolutBoundary.Error.incompleteHistory }
            for id in ref.goalIDs {
                guard let amount = amounts[id.revolutKey] else { throw RevolutBoundary.Error.incompleteHistory }
                _ = try amount.require(ref.currency, signed: true)
            }
        }
        // Always confirm the writer and membership, including when CloudKit has
        // delivered no month rows. A reader's valid frozen receipt grants no write.
        let current = try await state()
        guard current.status == "state", current.role == "writer", current.epoch == epoch,
              !current.recoveryRequired, current.cursor == throughCursor else { throw RevolutClientError.restricted }
        let scope = RevolutPresentationScope(assetIDs: Set(current.enrolledAssetIDs), goalIDs: Set(current.enrolledGoalIDs),
                                             catalogUnavailable: false, firstEnrollment: try current.historicalEnrollment(previouslyConfirmed: previouslyConfirmed) ?? [:])
        let expected = Set(goals.compactMap { key, iso -> UUID? in
            guard let id = UUID(uuidString: key), scope.mayIncludeBank(goalID: id, currency: iso, in: period) else { return nil }
            return id
        })
        let covered = Set(references.flatMap(\.goalIDs))
        guard expected == covered, Set(references.map(\.assetID)).isSubset(of: scope.assetIDs)
        else { throw RevolutBoundary.Error.incompleteHistory }
    }
}
#endif
