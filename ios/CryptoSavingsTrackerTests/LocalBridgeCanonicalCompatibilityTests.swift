import CryptoKit
import Foundation
import Testing
@testable import CryptoSavingsTracker

struct LocalBridgeCanonicalCompatibilityTests {
    @Test("Canonical snapshot bytes and dataset fingerprint stay stable across record permutations")
    func preservesCanonicalSnapshot() throws {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        func id(_ value: Int) -> UUID {
            UUID(uuidString: "00000000-0000-0000-0000-00000000000\(value)")!
        }
        let assets = [3, 2].map {
            BridgeAssetSnapshot(id: id($0), currency: "EUR", address: nil, chainId: nil)
        }
        let transactions = [5, 4].map {
            BridgeTransactionSnapshot(
                id: id($0), assetId: id(2), amount: 12.25, date: timestamp,
                sourceRawValue: "manual", externalId: nil, counterparty: nil, comment: nil
            )
        }
        let manifest = SnapshotManifest(
            snapshotID: id(1), canonicalEncodingVersion: "bridge-snapshot-v2", snapshotSchemaVersion: 3,
            exportedAt: timestamp, appModelSchemaVersion: "1",
            entityCounts: [BridgeEntityCount(name: "Asset", count: 2), BridgeEntityCount(name: "Transaction", count: 2)],
            baseDatasetFingerprint: "original-base"
        )

        for (assets, transactions) in [(assets, transactions), (Array(assets.reversed()), Array(transactions.reversed()))] {
            let snapshot = SnapshotEnvelope(
                manifest: manifest, goals: [], assets: assets, transactions: transactions,
                assetAllocations: [], allocationHistories: [], monthlyPlans: [],
                monthlyExecutionRecords: [], completedExecutions: [], executionSnapshots: [], completionEvents: []
            )
            let canonical = try snapshot.canonicalEncodingData()
            let digest = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
            #expect(digest == "296d4243a964ed1827ebf8015beba4110d9b6c4afb0efdbf37eb329e04753409")
            #expect(try snapshot.computedDatasetFingerprint() == "dc0eb14819d29d86bf383912d0e783f73ee98cf43b266be377283295bf0b4af4")
        }
    }
}
