import Foundation
import SwiftData

extension CashFlowService {
    func exchangeParts(source: Asset, outgoing: Transaction?, amount: Decimal) throws -> [CashFlowExchangePart] {
        guard source.isCrypto else { throw CashFlowServiceError.wrongExchangeAssetPair }
        let currency = source.currency
        guard CashFlowMath.valid(amount, currency: currency) else { throw CashFlowServiceError.invalidAmount }
        let state = try ledger.read()
        guard source.isManuallyTracked else {
            // The importer has a rolling window. An apparent chain balance before the
            // withdrawal cannot prove every historical allocation was funded.
            throw CashFlowServiceError.uncertainHistory
        }
        let capacities: [CashFlowExchangePart]
        if let outgoing {
            guard outgoing.asset?.id == source.id, outgoing.source == .manual,
                  Self.isEligibleMovement(outgoing, positive: false) else {
                throw CashFlowServiceError.invalidMovement
            }
            capacities = try historicalManualCapacities(source: source, outgoing: outgoing, state: state)
        } else {
            capacities = splitCapacities(source: source, balance: directBalance(source, state: state), state: state)
        }
        guard capacities.reduce(0, { $0 + $1.amount }) >= amount else {
            throw CashFlowServiceError.insufficientFunds
        }
        return try CashFlowMath.apportion(amount, scale: MoneyQuantizer.minorUnits(for: currency), weights: capacities)
            .filter { $0.amount > 0 }
    }

    func exchangePreview(
        parts: [CashFlowExchangePart], received: Decimal, sourceCurrency: String, cashCurrency: String
    ) throws -> [CashFlowExchangePart] {
        guard CashFlowMath.valid(received, currency: cashCurrency),
              parts.allSatisfy({ CashFlowMath.valid($0.amount, currency: sourceCurrency, zero: true) }) else {
            throw CashFlowServiceError.invalidAmount
        }
        return try CashFlowMath.apportion(received, scale: MoneyQuantizer.minorUnits(for: cashCurrency), weights: parts)
    }

    func matchingLegacyDebits(outgoing: Transaction) throws -> [Transaction] {
        guard outgoing.isVerifiedOnChainMovement, Self.isEligibleMovement(outgoing, positive: false),
              let source = outgoing.asset else { return [] }
        let exact = quantize(CashFlowMath.decimal(outgoing.amount), currency: source.currency)
        return (source.transactions ?? [])
            .filter { $0.source == .manual && quantize(CashFlowMath.decimal($0.amount), currency: source.currency) == exact }
            .sorted { $0.date > $1.date }
    }

    func recordExchange(
        source: Asset,
        cash: Asset,
        outgoing: Transaction?,
        sent: Decimal,
        sentAt: Date,
        receipt: Transaction? = nil,
        received: Decimal?,
        receivedAt: Date? = nil,
        expectedCash: Decimal? = nil,
        parts: [CashFlowExchangePart],
        existing: CashFlowRevision? = nil,
        draft: Bool = false,
        fee: CashFlowFee? = nil,
        legacyDuplicateDebit: Transaction? = nil
    ) async throws -> CashFlowRevision {
        guard source.isCrypto, cash.isOrdinaryCashFlowFiat else { throw CashFlowServiceError.wrongExchangeAssetPair }
        try checkDuplicateAsset(source)
        let sourceCurrency = source.currency.uppercased()
        let cashCurrency = cash.currency.uppercased()
        guard CashFlowMath.valid(sent, currency: sourceCurrency),
              expectedCash.map({ CashFlowMath.valid($0, currency: cashCurrency) }) ?? true,
              received.map({ CashFlowMath.valid($0, currency: cashCurrency) }) ?? true else {
            throw CashFlowServiceError.invalidAmount
        }
        let debitDate = outgoing?.date ?? sentAt
        let creditDate = received == nil ? nil : (receipt?.date ?? receivedAt ?? existing?.cashDate ?? Date())
        guard debitDate <= Date(), creditDate.map({ $0 >= debitDate && $0 <= Date() }) ?? true,
              receipt == nil || received != nil else {
            throw CashFlowServiceError.invalidDate
        }
        let status: CashFlowStatus = draft ? .draft : (received == nil ? .awaitingCash : .recorded)
        if status.affectsBalances, outgoing == nil, !source.isManuallyTracked {
            throw CashFlowServiceError.invalidMovement
        }
        let initialState = try ledger.read()
        try ensureEditable(existing, state: initialState)
        if let existing {
            guard existing.kind == .exchange else { throw CashFlowServiceError.changedEntry }
            if existing.status.affectsBalances {
                guard !draft, existing.subjectAssetID == source.id, existing.linkedMovementID == outgoing?.id,
                      existing.movementDate == debitDate, outgoing != nil || existing.movementAmount == sent else {
                    throw CashFlowServiceError.changedEntry
                }
            }
            if existing.status == .recorded {
                guard status == .recorded, existing.cashAssetID == cash.id else {
                    throw CashFlowServiceError.changedEntry
                }
            }
        }

        // A linked debit is present in currentAmount already. Add it back for
        // validating the split, but never write it to the balance effects.
        let current = status.affectsBalances ? try await currentBalance(asset: source) : 0
        let currentFeeBalance: Decimal?
        if status.affectsBalances, let fee, fee.asset.id != source.id {
            currentFeeBalance = try await currentBalance(asset: fee.asset)
        } else {
            currentFeeBalance = nil
        }

        let state = try ledger.read()
        try ensureEditable(existing, state: state)
        guard !state.blockedAssetIDs.contains(cash.id), source.currency.uppercased() == sourceCurrency,
              cash.currency.uppercased() == cashCurrency, cash.isOrdinaryCashFlowFiat else {
            throw CashFlowServiceError.changedEntry
        }
        if status.affectsBalances, outgoing == nil, !source.isManuallyTracked {
            throw CashFlowServiceError.invalidMovement
        }
        let operationID = existing?.operationID
        let key = outgoing.map(Self.movementKey)
            ?? (existing?.status.affectsBalances == true ? existing?.entryKey : nil)
        let matching = state.entries.first {
            $0.operationID != operationID && key != nil && $0.entryKey == key && $0.status != .cancelled
        }
        if let matching {
            if matching.kind == .exchange, matching.status == status, matching.subjectAssetID == source.id,
               matching.cashAssetID == cash.id,
               matching.movementAmount == sent, matching.cashAmount == received, matching.cashDate == creditDate,
               Set(matching.exchangeParts) == Set(parts), matching.feeAmount == fee?.amount,
               matching.feeAssetID == fee?.asset.id, matching.feeDestination == fee?.destination,
               matching.feeTransactionID == fee?.transaction?.id, matching.linkedReceiptID == receipt?.id,
               matching.expectedCash == expectedCash, matching.legacyDuplicateDebitID == legacyDuplicateDebit?.id {
                return matching
            }
            throw CashFlowServiceError.duplicateMovement
        }
        if let receipt, let received {
            try validateLinked(receipt, asset: cash, amount: received, state: state, operationID: operationID)
        }

        var debitParts = parts.filter { $0.amount != 0 }
        let feeOnSource = fee?.asset.id == source.id ? (fee?.amount ?? 0) : .zero
        let feeIsIncludedInDebit = feeOnSource > 0 && fee?.transaction == nil
        let expectedDebit = sent + (feeIsIncludedInDebit ? feeOnSource : 0)
        if let duplicate = legacyDuplicateDebit {
            guard let outgoing, try matchingLegacyDebits(outgoing: outgoing).contains(where: { $0.id == duplicate.id }),
                  duplicate.id != fee?.transaction?.id else { throw CashFlowServiceError.invalidMovement }
            try validateLinked(duplicate, asset: source, amount: -expectedDebit, state: state, operationID: operationID)
        }
        if let outgoing {
            try validateLinked(outgoing, asset: source, amount: -expectedDebit, state: state, operationID: operationID)
        }
        if let fee {
            guard CashFlowMath.valid(fee.amount, currency: fee.asset.currency) else {
                throw CashFlowServiceError.invalidAmount
            }
            if let movement = fee.transaction {
                let otherIDs = [outgoing?.id, receipt?.id].compactMap { $0 }
                guard !otherIDs.contains(movement.id) else { throw CashFlowServiceError.duplicateMovement }
                try validateLinked(movement, asset: fee.asset, amount: -fee.amount, state: state, operationID: operationID)
            } else if fee.asset.id != source.id, !fee.asset.isManuallyTracked {
                throw CashFlowServiceError.invalidMovement
            }
            if fee.asset.id == source.id {
                debitParts = merged(debitParts + [CashFlowExchangePart(destination: fee.destination, amount: fee.amount)])
            }
        }

        var revision = CashFlowRevision(kind: .exchange, status: status)
        if let existing {
            revision.operationID = existing.operationID
            revision.parentRevisionIDs = [existing.revisionID]
        }
        revision.entryKey = key
        revision.subjectAssetID = source.id
        revision.cashAssetID = cash.id
        revision.movementDate = debitDate
        revision.cashDate = creditDate
        revision.movementAmount = sent
        revision.cashAmount = received
        revision.expectedCash = expectedCash
        revision.rate = received.map { $0 / sent }
        revision.exchangeParts = parts.sorted { $0.id < $1.id }
        revision.referencedTransactionIDs = [outgoing?.id, receipt?.id, fee?.transaction?.id, legacyDuplicateDebit?.id].compactMap { $0 }
        revision.linkedMovementID = outgoing?.id
        revision.linkedReceiptID = receipt?.id
        revision.feeAmount = fee?.amount
        revision.feeAssetID = fee?.asset.id
        revision.feeDestination = fee?.destination
        revision.feeTransactionID = fee?.transaction?.id
        revision.legacyDuplicateDebitID = legacyDuplicateDebit?.id
        revision.baseStateToken = try ledger.baseStateToken(
            for: revision.affectedAssetIDs, excluding: operationID
        )
        guard status.affectsBalances else {
            try ledger.commit(revision)
            return revision
        }

        try validateParts(parts, amount: sent, currency: sourceCurrency)
        let linkedSource = try legacyAutoDeltas(outgoing, asset: source)
            .merging(legacyAutoDeltas(legacyDuplicateDebit, asset: source), uniquingKeysWith: +)
        let linkedFee = try legacyAutoDeltas(fee?.transaction, asset: fee?.asset ?? source)
        let sourceLegacy = feeOnSource > 0 ? linkedSource.merging(linkedFee, uniquingKeysWith: +) : linkedSource
        let linkedDebit = (outgoing == nil ? 0 : expectedDebit) + (feeOnSource > 0 && fee?.transaction != nil ? feeOnSource : 0)
        let neutralized = legacyDuplicateDebit == nil ? 0 : expectedDebit
        let before = current - balanceAdjustment(existing, assetID: source.id) + linkedDebit + neutralized
        let sourceCapacity = splitCapacities(
            source: source, balance: before, state: state, excluding: operationID, undoLinkedAllocation: sourceLegacy
        )
        if let existing, existing.status.affectsBalances,
           existing.subjectAssetID == source.id, existing.linkedMovementID == outgoing?.id,
           existing.movementDate == debitDate, existing.movementAmount == sent, Set(existing.exchangeParts) == Set(parts),
           existing.feeAmount == fee?.amount, existing.feeAssetID == fee?.asset.id,
           existing.feeDestination == fee?.destination, existing.feeTransactionID == fee?.transaction?.id,
           existing.legacyDuplicateDebitID == legacyDuplicateDebit?.id {
            // A receipt correction doesn't spend crypto again. It can be filed long
            // after the originally verified debit, even if the source is now empty.
        } else {
            try validateCapacity(debitParts, against: sourceCapacity)
        }
        stageDebits(debitParts, source: source, date: debitDate, legacyDeltas: sourceLegacy, revision: &revision)
        let manualDebit = sent + feeOnSource - linkedDebit
        if manualDebit > 0 {
            revision.balanceDeltas.append(.init(assetID: source.id, amount: -manualDebit, date: debitDate))
        }
        if let duplicate = legacyDuplicateDebit {
            revision.balanceDeltas.append(.init(assetID: source.id, amount: neutralized, date: duplicate.date))
        }

        if let fee, fee.asset.id != source.id, let currentFeeBalance {
            let date = fee.transaction?.date ?? debitDate
            let available = currentFeeBalance - balanceAdjustment(existing, assetID: fee.asset.id)
                + (fee.transaction == nil ? 0 : fee.amount)
            let capacity = splitCapacities(
                source: fee.asset, balance: available, state: state, excluding: operationID, undoLinkedAllocation: linkedFee
            )
            let part = CashFlowExchangePart(destination: fee.destination, amount: fee.amount)
            try validateCapacity([part], against: capacity)
            stageDebits([part], source: fee.asset, date: date, legacyDeltas: linkedFee, revision: &revision)
            if fee.transaction == nil {
                revision.balanceDeltas.append(.init(assetID: fee.asset.id, amount: -fee.amount, date: date))
            }
        }
        if let received, let creditDate {
            let apportioned = try exchangePreview(
                parts: parts, received: received, sourceCurrency: sourceCurrency, cashCurrency: cashCurrency
            )
            let history = try legacyAutoDeltas(receipt, asset: cash)
            stageAllocations(apportioned, asset: cash, date: creditDate, sign: 1, legacyDeltas: history, revision: &revision)
            if receipt == nil {
                revision.balanceDeltas.append(.init(assetID: cash.id, amount: received, date: creditDate))
            }
            // A downward correction must not take cash already protected for a payment.
            try validateCashCredit(cash: cash, state: state, previous: existing, candidate: revision)
        }

        try ledger.commit(revision)
        return revision
    }

    func linkOwnTransfer(
        outgoing: Transaction, incoming: Transaction, parts: [CashFlowExchangePart]
    ) async throws -> CashFlowRevision {
        guard Self.isEligibleMovement(outgoing, positive: false), Self.isEligibleMovement(incoming, positive: true),
              let source = outgoing.asset, let destination = incoming.asset, source.id != destination.id,
              source.currency.caseInsensitiveCompare(destination.currency) == .orderedSame,
              outgoing.date <= incoming.date, incoming.date <= Date() else {
            throw CashFlowServiceError.sameWallet
        }
        try checkDuplicateAsset(source)
        try checkDuplicateAsset(destination)
        let currency = source.currency
        let amount = quantize(CashFlowMath.decimal(incoming.amount), currency: currency)
        let debit = quantize(CashFlowMath.decimal(-outgoing.amount), currency: currency)
        guard CashFlowMath.valid(amount, currency: currency), amount == debit else {
            throw CashFlowServiceError.invalidMovement
        }
        try validateParts(parts, amount: amount, currency: currency)
        let balance = try await currentBalance(asset: source)
        _ = try await currentBalance(asset: destination)
        let state = try ledger.read()
        guard source.currency.caseInsensitiveCompare(currency) == .orderedSame,
              destination.currency.caseInsensitiveCompare(currency) == .orderedSame else {
            throw CashFlowServiceError.changedEntry
        }
        try validateLinked(outgoing, asset: source, amount: -amount, state: state, operationID: nil)
        try validateLinked(incoming, asset: destination, amount: amount, state: state, operationID: nil)
        let linkedOutgoing = try legacyAutoDeltas(outgoing, asset: source)
        let linkedIncoming = try legacyAutoDeltas(incoming, asset: destination)
        try validateCapacity(parts, against: splitCapacities(
            source: source, balance: balance + amount, state: state, undoLinkedAllocation: linkedOutgoing
        ))

        var revision = CashFlowRevision(kind: .ownTransfer, status: .recorded)
        revision.subjectAssetID = source.id
        revision.cashAssetID = destination.id
        revision.entryKey = Self.movementKey(outgoing)
        revision.linkedMovementID = outgoing.id
        revision.linkedReceiptID = incoming.id
        revision.referencedTransactionIDs = [outgoing.id, incoming.id]
        revision.movementAmount = amount
        revision.movementDate = outgoing.date
        revision.cashDate = incoming.date
        revision.exchangeParts = parts
        revision.baseStateToken = try ledger.baseStateToken(for: [source.id, destination.id])
        stageDebits(parts, source: source, date: outgoing.date, legacyDeltas: linkedOutgoing, revision: &revision)
        stageAllocations(parts, asset: destination, date: incoming.date, sign: 1, legacyDeltas: linkedIncoming, revision: &revision)
        if let reserved = parts.first(where: { $0.destination == .reserve }), reserved.amount > 0 {
            revision.reserveDeltas.append(.init(assetID: destination.id, amount: reserved.amount))
        }
        try ledger.commit(revision)
        return revision
    }

    private func historicalManualCapacities(
        source: Asset, outgoing: Transaction, state: CashFlowLedgerState
    ) throws -> [CashFlowExchangePart] {
        let date = outgoing.date
        let history = try context.fetch(FetchDescriptor<AllocationHistory>())
            .filter { $0.assetId == source.id }
            .sorted {
                if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                return $0.effectiveCreatedAt < $1.effectiveCreatedAt
            }
        let entries = state.entries.filter { $0.status.affectsBalances }
        var targets: [UUID: Decimal] = [:]
        for record in history where record.timestamp < date {
            if let goal = record.goalId { targets[goal] = CashFlowMath.decimal(record.amount) }
        }
        for entry in entries {
            for delta in entry.allocationDeltas where delta.assetID == source.id && delta.date < date {
                targets[delta.goalID, default: 0] += delta.amount
            }
        }
        let currentTargets = projectedAllocations(source, state: state)
        guard currentTargets.keys.allSatisfy({ targets[$0] != nil || currentTargets[$0, default: 0] == 0 }),
              !history.contains(where: { $0.timestamp == date && $0.sourceTransactionId != outgoing.id }),
              !(source.transactions ?? []).contains(where: { $0.date == date && $0.id != outgoing.id }),
              !entries.contains(where: { entry in entry.affectedAssetIDs.contains(source.id) && entry.recordedAt >= date &&
                  entry.reserveDeltas.contains(where: { $0.assetID == source.id }) }) else {
            throw CashFlowServiceError.uncertainHistory
        }
        let knownManual = (source.transactions ?? []).filter { $0.source == .manual && $0.date < date }
            .reduce(Decimal.zero) { $0 + CashFlowMath.decimal($1.amount) }
        let knownEffects = entries.flatMap(\.balanceDeltas).filter { $0.assetID == source.id && $0.date < date }
            .reduce(Decimal.zero) { $0 + $1.amount }
        return capacities(allocations: targets, reserve: state.reserve(for: source.id),
                          balance: knownManual + knownEffects, currency: source.currency)
    }

    private func splitCapacities(
        source: Asset, balance: Decimal, state: CashFlowLedgerState, excluding operationID: UUID? = nil,
        undoLinkedAllocation: [UUID: Decimal] = [:]
    ) -> [CashFlowExchangePart] {
        var targets = projectedAllocations(source, state: state, excluding: operationID)
        for (goalID, delta) in undoLinkedAllocation { targets[goalID, default: 0] -= delta }
        return capacities(allocations: targets,
                   reserve: state.reserve(for: source.id, excluding: operationID),
                   balance: balance, currency: source.currency)
    }

    private func capacities(
        allocations: [UUID: Decimal], reserve: Decimal, balance: Decimal, currency: String
    ) -> [CashFlowExchangePart] {
        let scale = MoneyQuantizer.minorUnits(for: currency)
        let normalBalance = CashFlowMath.rounded(max(0, balance), scale: scale, mode: .down)
        let targets = allocations.filter { $0.value > 0 }.sorted { $0.key.uuidString < $1.key.uuidString }
        let total = targets.reduce(0) { $0 + $1.value }
        let ratio = total > normalBalance && total > 0 ? normalBalance / total : 1
        let goals = targets.map {
            CashFlowExchangePart(destination: .goal($0.key), amount: CashFlowMath.rounded($0.value * ratio, scale: scale, mode: .down))
        }
        let reserved = min(max(0, normalBalance - total), max(0, reserve))
        let free = max(0, normalBalance - total - reserved)
        return (goals + [.init(destination: .reserve, amount: reserved), .init(destination: .unallocated, amount: free)])
            .filter { $0.amount > 0 }
    }

    private func validateParts(_ parts: [CashFlowExchangePart], amount: Decimal, currency: String) throws {
        guard Set(parts.map(\.destination)).count == parts.count,
              parts.allSatisfy({ CashFlowMath.valid($0.amount, currency: currency, zero: true) }),
              parts.reduce(Decimal.zero, { $0 + $1.amount }) == amount else {
            throw CashFlowServiceError.invalidSplit
        }
        let active = Set(try context.fetch(FetchDescriptor<Goal>()).filter { $0.lifecycleStatus == .active }.map(\.id))
        for part in parts where part.amount > 0 {
            if case .goal(let goalID) = part.destination, !active.contains(goalID) {
                throw CashFlowServiceError.inactiveGoal
            }
        }
    }

    private func validateCapacity(_ parts: [CashFlowExchangePart], against available: [CashFlowExchangePart]) throws {
        let limits = Dictionary(uniqueKeysWithValues: available.map { ($0.destination, $0.amount) })
        if parts.contains(where: { $0.amount > limits[$0.destination, default: 0] }) {
            throw CashFlowServiceError.insufficientFunds
        }
    }

    private func merged(_ parts: [CashFlowExchangePart]) -> [CashFlowExchangePart] {
        Dictionary(grouping: parts, by: \.destination).map { destination, grouped in
            CashFlowExchangePart(destination: destination, amount: grouped.reduce(0) { $0 + $1.amount })
        }.sorted { $0.id < $1.id }
    }

    private func balanceAdjustment(_ entry: CashFlowRevision?, assetID: UUID) -> Decimal {
        guard let entry, entry.status.affectsBalances else { return 0 }
        return entry.balanceDeltas.filter { $0.assetID == assetID }.reduce(0) { $0 + $1.amount }
    }

    private func stageDebits(
        _ parts: [CashFlowExchangePart], source: Asset, date: Date, legacyDeltas: [UUID: Decimal],
        revision: inout CashFlowRevision
    ) {
        stageAllocations(parts, asset: source, date: date, sign: -1, legacyDeltas: legacyDeltas, revision: &revision)
        if let reserved = parts.first(where: { $0.destination == .reserve }), reserved.amount > 0 {
            revision.reserveDeltas.append(.init(assetID: source.id, amount: -reserved.amount))
        }
    }

    private func stageAllocations(
        _ parts: [CashFlowExchangePart], asset: Asset, date: Date, sign: Decimal, legacyDeltas: [UUID: Decimal],
        revision: inout CashFlowRevision
    ) {
        var changes = legacyDeltas.mapValues { -$0 }
        for part in parts {
            if case .goal(let goalID) = part.destination { changes[goalID, default: 0] += sign * part.amount }
        }
        for (goalID, change) in changes.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where change != 0 {
            revision.allocationDeltas.append(.init(assetID: asset.id, goalID: goalID, amount: change, date: date))
        }
    }

    private func validateCashCredit(
        cash: Asset, state: CashFlowLedgerState, previous: CashFlowRevision?, candidate: CashFlowRevision
    ) throws {
        let newBalance = directBalance(cash, state: state) - balanceAdjustment(previous, assetID: cash.id)
            + balanceAdjustment(candidate, assetID: cash.id)
        var after = projectedAllocations(cash, state: state, excluding: previous?.operationID)
        for delta in candidate.allocationDeltas where delta.assetID == cash.id {
            after[delta.goalID, default: 0] += delta.amount
        }
        guard newBalance >= after.values.reduce(0, +),
              after.allSatisfy({ $0.value >= state.protected(for: cash.id, goalID: $0.key) }) else {
            throw CashFlowServiceError.insufficientFunds
        }
    }
}
