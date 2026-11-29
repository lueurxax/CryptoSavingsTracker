#if REVOLUT_SANDBOX
import CryptoKit
import Foundation
import SwiftData

extension RevolutBoundary {
    private static func operationID(_ fields: [String]) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(fields.joined(separator: "|").utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func monthMembers(in context: ModelContext, goalIDs: Set<UUID>, period: RevolutClosedPeriod? = nil) throws -> [UUID: Set<UUID>] {
        let rows = try markers(in: context)
        let scope = RevolutPresentationScope.current(rows)
        let goalIDs = goalIDs.filter { id in
            guard let period, let first = scope.firstEnrollment[id.revolutKey] else { return true }
            return !period.closedBeforeEnrollment(first)
        }
        var members = [UUID: Set<UUID>]()
        for row in rows {
            if let goalID = row.goalID, goalIDs.contains(goalID) {
                members[row.assetID, default: []].insert(goalID)
            }
        }
        // An authenticated catalogue can precede this device's SwiftData records.
        // Never close a partially imported period from the ordinary calculation.
        if let known = RevolutSandboxClient.shared.disclosureEnrollment {
            let missing = known.goalIDs.intersection(goalIDs).subtracting(members.values.flatMap { $0 })
            guard missing.isEmpty else { throw Error.incompleteHistory }
        } else if !goalIDs.isEmpty { throw Error.incompleteHistory }
        return members
    }

    static func trackMonth(in context: ModelContext, record: MonthlyExecutionRecord, goalIDs: Set<UUID>, active: Bool = true) throws -> [ClosedMonthReference] {
        let rows = try markers(in: context)
        let zone = rows.first { $0.trackingMonth == record.monthLabel }?.timeZoneID ?? TimeZone.current.identifier
        var references = [ClosedMonthReference]()
        for (assetID, ids) in try monthMembers(in: context, goalIDs: goalIDs) {
            let selected: Set<UUID> = active ? ids : []
            try RevolutSandboxClient.shared.trackMonth(assetID: assetID, month: record.monthLabel, timeZone: zone,
                                                       goalIDs: selected)
            let matching = rows.filter { $0.assetID == assetID }
            guard let currency = matching.first?.currency else { throw Error.incompleteHistory }
            references.append(ClosedMonthReference(assetID: assetID, goalIDs: ids, currency: currency,
                                                  splitRevision: matching.map(\.splitRevision).max() ?? 0, zone: zone))
        }
        return references
    }

    static func addBankContributions(to ordinary: [UUID: Double], for record: MonthlyExecutionRecord,
                                     in context: ModelContext, confirmedFirstEnrollment: [String: TimeInterval]? = nil) async throws -> [UUID: Double] {
        var totals = ordinary
        let rows = try markers(in: context)
        let zone = rows.first { $0.monthLabel == record.monthLabel || $0.trackingMonth == record.monthLabel }?.timeZoneID
            ?? TimeZone.current.identifier
        let closed = record.status == .closed
        let members: [UUID: Set<UUID>]
        if closed {
            let closedRows = rows.filter { $0.monthLabel == record.monthLabel }
            members = Dictionary(grouping: closedRows, by: \.assetID).mapValues { Set($0.compactMap(\.goalID)) }
            var scope = RevolutPresentationScope.current(rows)
            if let confirmedFirstEnrollment { scope.firstEnrollment = confirmedFirstEnrollment }
            let frozen = record.completedExecution?.goalSnapshots ?? record.snapshot?.goalSnapshots ?? []
            guard let completedAt = record.completedExecution?.completedAt ?? record.completedAt
            else { throw Error.incompleteHistory }
            let period = RevolutClosedPeriod(month: record.monthLabel, completedAt: completedAt, markers: rows)
            let expected = Set(frozen.compactMap {
                scope.mayIncludeBank(goalID: $0.goalId, currency: $0.currency, in: period) ? $0.goalId : nil
            }).union(scope.goalIDs.intersection(record.goalIds).filter { id in
                guard let first = scope.firstEnrollment[id.revolutKey] else { return true }
                return !period.closedBeforeEnrollment(first)
            })
            guard expected.isSubset(of: Set(members.values.flatMap { $0 })) else { throw Error.incompleteHistory }
        } else {
            members = try monthMembers(in: context, goalIDs: Set(record.goalIds))
        }
        let client = RevolutSandboxClient.shared
        for (assetID, ids) in members {
            let amounts: [UUID: Int64]
            if closed {
                let response = try await client.readMonth(assetID: assetID, month: record.monthLabel)
                guard response.status == "closed", response.assetID == assetID, response.month == record.monthLabel,
                      let iso = rows.first(where: { $0.assetID == assetID })?.currency, response.currency == iso,
                      let values = response.contributions else { throw Error.incompleteHistory }
                amounts = try Dictionary(uniqueKeysWithValues: ids.map { id in
                    guard let amount = values[id.uuidString.lowercased()] else { throw Error.incompleteHistory }
                    return (id, try amount.require(iso, signed: true))
                })
            } else {
                amounts = try await client.contributions(assetID: assetID, month: record.monthLabel, timeZone: zone, goalIDs: ids)
            }
            for (id, cents) in amounts where ids.contains(id) {
                guard let exact = RevolutPresentationScope.combined(ordinary: totals[id, default: 0], nativeMinor: Decimal(cents)),
                      let compatible = RevolutPresentationScope.legacyAmount(exact) else { throw Error.incompleteHistory }
                totals[id] = compatible
            }
        }
        return totals
    }

    struct ClosedMonthReference {
        let assetID: UUID
        let goalIDs: Set<UUID>
        let currency: String
        let splitRevision: Int
        let zone: String
    }

    static func closeMonth(in context: ModelContext, record: MonthlyExecutionRecord,
                           goalIDs: Set<UUID>) async throws -> [ClosedMonthReference] {
        let rows = try markers(in: context)
        let client = RevolutSandboxClient.shared
        let zone = rows.first { $0.monthLabel == record.monthLabel || $0.trackingMonth == record.monthLabel }?.timeZoneID ?? TimeZone.current.identifier
        var references: [ClosedMonthReference] = []
        let period = RevolutClosedPeriod(month: record.monthLabel, completedAt: record.completedAt ?? .now, markers: rows)
        for (assetID, ids) in try monthMembers(in: context, goalIDs: goalIDs, period: period) {
            let relevant = rows.filter { $0.assetID == assetID }
            guard let currency = relevant.first?.currency else { throw Error.incompleteHistory }
            let cursor = client.confirmedCursor
            let operation = operationID(["close", record.id.uuidString, assetID.uuidString, record.monthLabel, zone,
                                         String(cursor)] + ids.map(\.uuidString).sorted())
            let receipt = try await client.closeMonth(assetID: assetID, month: record.monthLabel, timeZone: zone,
                                                       throughCursor: cursor, goalIDs: ids, operationID: operation)
            guard receipt.status == "closed", receipt.currency == currency, receipt.assetID == assetID,
                  receipt.month == record.monthLabel, let received = receipt.cursor, received <= client.confirmedCursor
            else { throw Error.incompleteHistory }
            guard let tracked = receipt.contributions else { throw Error.incompleteHistory }
            let frozenIDs = try Set(tracked.map { key, amount -> UUID in
                guard let id = UUID(uuidString: key), id.revolutKey == key else { throw Error.incompleteHistory }
                _ = try amount.require(currency, signed: true)
                return id
            })
            references.append(ClosedMonthReference(assetID: assetID, goalIDs: ids.intersection(frozenIDs), currency: currency,
                                                   splitRevision: relevant.map(\.splitRevision).max() ?? 0, zone: zone))
        }
        return references
    }

    /// The ordinary CloudKit execution snapshot holds only this lookup. Native
    /// dated evidence stays at the owner service and is fetched again on reopen.
    static func stageMonthReferences(_ refs: [ClosedMonthReference], month: String,
                                     in context: ModelContext, tracking: Bool = false) throws -> [RevolutEnrollmentMarker] {
        let rows = try markers(in: context)
        var added = [RevolutEnrollmentMarker]()
        for ref in refs {
            let present = Set(rows.filter { (tracking ? $0.trackingMonth : $0.monthLabel) == month && $0.assetID == ref.assetID }.compactMap(\.goalID))
            if tracking, !rows.contains(where: { $0.assetID == ref.assetID && $0.trackingMonth == month && $0.goalID == nil }) {
                let header = RevolutEnrollmentMarker(assetID: ref.assetID, goalID: nil, currency: ref.currency, splitRevision: ref.splitRevision)
                header.trackingMonth = month
                header.timeZoneID = ref.zone
                context.insert(header)
                added.append(header)
            }
            for id in ref.goalIDs.subtracting(present) {
                let row = RevolutEnrollmentMarker(assetID: ref.assetID, goalID: id, currency: ref.currency, splitRevision: ref.splitRevision)
                if tracking { row.trackingMonth = month } else { row.monthLabel = month }
                row.timeZoneID = ref.zone
                context.insert(row)
                added.append(row)
            }
        }
        return added
    }
}
#endif
