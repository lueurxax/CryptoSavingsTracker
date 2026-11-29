#if REVOLUT_SANDBOX
import Foundation
import SwiftData

/// Internal export of ordinary goal assignments. Only these four fields have a CSV representation.
enum RevolutSandboxCSV {
    struct Row {
        let assetID: UUID
        let goalID: UUID
        let currency: String
        let assigned: Double
    }

    static func file(in context: ModelContext) throws -> URL {
        try file(in: context, excluding: RevolutBoundary.disclosureExclusions(in: context))
    }

    static func file(in context: ModelContext, excluding excluded: RevolutDisclosureIDs) throws -> URL {
        let allocations = try context.fetch(FetchDescriptor<AssetAllocation>())
        let rows: [Row] = allocations.compactMap { allocation in
            guard let asset = allocation.asset, let goal = allocation.goal else { return nil }
            return Row(assetID: asset.id, goalID: goal.id, currency: asset.currency, assigned: allocation.amountValue)
        }
        let contents = encode(rows, excludingAssets: excluded.assetIDs, excludingGoals: excluded.goalIDs)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("assignments-\(UUID().uuidString).csv")
        try Data(contents.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    static func encode(_ rows: [Row], excludingAssets: Set<UUID>, excludingGoals: Set<UUID>) -> String {
        var lines = ["asset_id,goal_id,currency,assigned"]
        let ordered = rows.sorted { ($0.assetID.uuidString, $0.goalID.uuidString) < ($1.assetID.uuidString, $1.goalID.uuidString) }
        for row in ordered {
            guard !excludingAssets.contains(row.assetID), !excludingGoals.contains(row.goalID),
                  row.assigned.isFinite, row.assigned >= 0,
                  !row.currency.isEmpty, row.currency.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) })
            else { continue }
            lines.append([row.assetID.uuidString, row.goalID.uuidString, row.currency, String(row.assigned)].joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
#endif
