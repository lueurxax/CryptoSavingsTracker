import Foundation
import SwiftData

nonisolated enum CashFlowKind: String, Codable, Sendable {
    case salary, replacement, exchange, ownTransfer, plan, protection, cashCount
}

nonisolated enum CashFlowStatus: String, Codable, Sendable {
    case draft, awaitingCash, recorded, cancelled

    var affectsBalances: Bool { self == .recorded || self == .awaitingCash }
}

nonisolated struct CashFlowAllocationDelta: Codable, Equatable, Sendable {
    var assetID: UUID
    var goalID: UUID
    var amount: Decimal
    var date: Date
}

nonisolated struct CashFlowBalanceDelta: Codable, Equatable, Sendable {
    var assetID: UUID
    var amount: Decimal
    var date: Date
}

nonisolated struct CashFlowReserveDelta: Codable, Equatable, Sendable {
    var assetID: UUID
    var amount: Decimal
}

nonisolated struct CashFlowPlanSettings: Codable, Equatable, Sendable {
    // Plans written before currency selection always stored amounts in EUR.
    static let legacyCurrency = "EUR"

    var through: Date
    var spending: Decimal
    var currencyCode: String? = nil

    var currency: String { currencyCode?.uppercased() ?? Self.legacyCurrency }
}

nonisolated struct CashFlowProtection: Codable, Equatable, Sendable {
    var assetID: UUID
    var goalID: UUID
    var amount: Decimal
    var due: Date
    var paymentAmount: Decimal? = nil
}

/// Each revision is an entire revision of an operation. The constituent effects
/// travel in the same SwiftData/CloudKit record and are projected together.
nonisolated struct CashFlowRevision: Codable, Equatable, Sendable {
    var kind: CashFlowKind
    var status: CashFlowStatus
    var operationID: UUID = UUID()
    var revisionID: UUID = UUID()
    var parentRevisionIDs: [UUID] = []
    var observedRevisionIDs: [UUID] = []
    var observedAssetBalances: [UUID: Decimal] = [:]
    var recordedAt: Date = Date()
    var entryKey: String? = nil
    var referencedTransactionIDs: [UUID] = []
    var allocationDeltas: [CashFlowAllocationDelta] = []
    var balanceDeltas: [CashFlowBalanceDelta] = []
    var reserveDeltas: [CashFlowReserveDelta] = []
    var planSettings: CashFlowPlanSettings? = nil
    var protection: CashFlowProtection? = nil
    var subjectAssetID: UUID? = nil
    var cashAssetID: UUID? = nil
    var movementAmount: Decimal? = nil
    var cashAmount: Decimal? = nil
    var movementDate: Date? = nil
    var cashDate: Date? = nil
    var expectedCash: Decimal? = nil
    var contributionMonth: String? = nil
    var rate: Decimal? = nil
    var exchangeParts: [CashFlowExchangePart] = []
    var baseStateToken: String? = nil
    var feeAmount: Decimal? = nil
    var feeAssetID: UUID? = nil
    var feeDestination: CashFlowDestination? = nil
    var feeTransactionID: UUID? = nil
    var linkedMovementID: UUID? = nil
    var linkedReceiptID: UUID? = nil
    var legacyDuplicateDebitID: UUID? = nil

    var affectedAssetIDs: Set<UUID> {
        Set(allocationDeltas.map(\.assetID) + balanceDeltas.map(\.assetID) + reserveDeltas.map(\.assetID))
            .union([subjectAssetID, cashAssetID, feeAssetID, protection?.assetID].compactMap { $0 })
    }

    var affectedGoalIDs: Set<UUID> {
        let destinations = exchangeParts.map(\.destination) + [feeDestination].compactMap { $0 }
        let destinationGoals = destinations.compactMap { destination -> UUID? in
            if case .goal(let id) = destination { return id }
            return nil
        }
        return Set(allocationDeltas.map(\.goalID) + destinationGoals)
            .union([protection?.goalID].compactMap { $0 })
    }
}

@Model
final class CashFlowRevisionRecord {
    var revisionID: UUID = UUID()
    var version: Int = 1
    /// Optional to let older CloudKit records reach the decoder safely.
    var payload: Data?

    init(_ revision: CashFlowRevision) throws {
        revisionID = revision.revisionID
        payload = try JSONEncoder().encode(revision)
    }

    func decode() throws -> CashFlowRevision {
        guard version == 1, let payload else { throw CashFlowLedgerError.invalidRevision }
        let revision = try JSONDecoder().decode(CashFlowRevision.self, from: payload)
        guard revision.revisionID == revisionID else { throw CashFlowLedgerError.invalidRevision }
        return revision
    }
}
