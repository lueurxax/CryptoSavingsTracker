import Foundation

enum BridgeCanonicalValue {
    case object([(String, BridgeCanonicalValue)])
    case array([BridgeCanonicalValue])
    case string(String)
    case integer(Int64)
    case bool(Bool)
    case null

    func render(into output: inout String) {
        switch self {
        case let .object(pairs):
            output.append("{")
            for (index, pair) in pairs.enumerated() {
                if index > 0 { output.append(",") }
                output.append(bridgeCanonicalEscapedString(pair.0))
                output.append(":")
                pair.1.render(into: &output)
            }
            output.append("}")
        case let .array(values):
            output.append("[")
            for (index, value) in values.enumerated() {
                if index > 0 { output.append(",") }
                value.render(into: &output)
            }
            output.append("]")
        case let .string(value):
            output.append(bridgeCanonicalEscapedString(value))
        case let .integer(value):
            output.append(String(value))
        case let .bool(value):
            output.append(value ? "true" : "false")
        case .null:
            output.append("null")
        }
    }

    var data: Data {
        var output = ""
        render(into: &output)
        return Data(output.utf8)
    }
}

private func bridgeCanonicalObject(_ pairs: [(String, BridgeCanonicalValue)]) -> BridgeCanonicalValue {
    .object(pairs.sorted { lhs, rhs in lhs.0 < rhs.0 })
}

private func bridgeCanonicalEscapedString(_ string: String) -> String {
    let escaped = string.unicodeScalars.reduce(into: "") { result, scalar in
        switch scalar.value {
        case 0x22:
            result.append("\\\"")
        case 0x5C:
            result.append("\\\\")
        case 0x08:
            result.append("\\b")
        case 0x0C:
            result.append("\\f")
        case 0x0A:
            result.append("\\n")
        case 0x0D:
            result.append("\\r")
        case 0x09:
            result.append("\\t")
        case 0x00 ... 0x1F:
            result.append(String(format: "\\u%04X", scalar.value))
        default:
            result.unicodeScalars.append(scalar)
        }
    }
    return "\"\(escaped)\""
}

private func bridgeCanonicalMilliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000.0).rounded())
}

private func bridgeCanonicalDecimalString(_ value: Double) -> String {
    if value == 0 { return "0" }
    let decimal = Decimal(value)
    var normalized = decimal
    var rendered = NSDecimalString(&normalized, Locale(identifier: "en_US_POSIX"))
    if rendered == "-0" {
        return "0"
    }
    if rendered.contains(".") {
        while rendered.last == "0" {
            rendered.removeLast()
        }
        if rendered.last == "." {
            rendered.removeLast()
        }
    }
    return rendered
}

private func bridgeCanonicalUUID(_ uuid: UUID) -> String {
    uuid.uuidString.lowercased()
}

private func bridgeCanonicalNullableString(_ value: String?) -> BridgeCanonicalValue {
    value.map(BridgeCanonicalValue.string) ?? .null
}

private func bridgeCanonicalNullableUUID(_ value: UUID?) -> BridgeCanonicalValue {
    value.map { .string(bridgeCanonicalUUID($0)) } ?? .null
}

private func bridgeCanonicalNullableDate(_ value: Date?) -> BridgeCanonicalValue {
    value.map { .integer(bridgeCanonicalMilliseconds($0)) } ?? .null
}

private func bridgeCanonicalExecutionDate(
    _ key: String,
    _ date: Date?,
    snapshotSchemaVersion: Int
) -> [(String, BridgeCanonicalValue)] {
    guard let date else { return [(key, .null)] }
    let milliseconds = bridgeCanonicalMilliseconds(date)
    let rounded = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    var fields: [(String, BridgeCanonicalValue)] = [(key, .integer(milliseconds))]
    if snapshotSchemaVersion >= BridgeCapabilityManifest.protectedPlanningSchemaVersion, date != rounded {
        // An optional signed field preserves exact ordering without changing older millisecond wire bytes.
        let bits = String(date.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
        fields.append((key + "Exact", .string(bits)))
    }
    return fields
}

private func bridgeCanonicalNullableDecimal(_ value: Double?) -> BridgeCanonicalValue {
    value.map { .string(bridgeCanonicalDecimalString($0)) } ?? .null
}

private func bridgeCanonicalNullableData(_ value: Data?) -> BridgeCanonicalValue {
    value.map { .string($0.base64EncodedString()) } ?? .null
}

private func bridgeCanonicalEntityCounts(_ counts: [BridgeEntityCount]) -> BridgeCanonicalValue {
    .array(counts.map { count in
        .object([
            ("count", .integer(Int64(count.count))),
            ("name", .string(count.name))
        ])
    })
}

private func bridgeCanonicalExchangeRates(_ rates: [String: Double]) -> BridgeCanonicalValue {
    .object(rates.keys.sorted().map { key in
        (key, .string(bridgeCanonicalDecimalString(rates[key] ?? 0)))
    })
}

private func bridgeInferredFlexState(isSkipped: Bool, isProtected: Bool) -> String {
    if isSkipped { return "skipped" }
    return isProtected ? "protected" : "flexible"
}

private func bridgeCanonicalGoalSnapshots(
    _ goalSnapshots: [ExecutionGoalSnapshot],
    snapshotSchemaVersion: Int
) -> BridgeCanonicalValue {
    .array(goalSnapshots.sorted { $0.goalId.uuidString < $1.goalId.uuidString }.map { snapshot in
        var pairs: [(String, BridgeCanonicalValue)] = [
            ("currency", .string(snapshot.currency.uppercased())),
            ("goalId", .string(bridgeCanonicalUUID(snapshot.goalId))),
            ("goalName", .string(snapshot.goalName)),
            ("isProtected", .bool(snapshot.isProtected)),
            ("isSkipped", .bool(snapshot.isSkipped)),
            ("plannedAmount", .string(bridgeCanonicalDecimalString(snapshot.plannedAmount)))
        ]
        if snapshotSchemaVersion >= BridgeCapabilityManifest.protectedPlanningSchemaVersion {
            let departure = snapshot.contributionsAtGoalDeparture.map {
                bridgeCanonicalContributionSnapshots($0, snapshotSchemaVersion: snapshotSchemaVersion)
            }
            pairs.append(("contributionsAtGoalDeparture", departure ?? .null))
            let inferred = bridgeInferredFlexState(isSkipped: snapshot.isSkipped, isProtected: snapshot.isProtected)
            // The original v3 wire omitted Flex. Signed flags preserve that encoding when they suffice.
            if snapshot.flexState != inferred {
                pairs.append(("flexState", .string(snapshot.flexState)))
            }
            let beforeStart = snapshot.preStartContributions.map {
                bridgeCanonicalContributionSnapshots($0, snapshotSchemaVersion: snapshotSchemaVersion)
            }
            pairs.append(("preStartContributions", beforeStart ?? .null))
            pairs.append(("protectedMonthlyMinimum", bridgeCanonicalNullableDecimal(snapshot.protectedMonthlyMinimum)))
        }
        return bridgeCanonicalObject(pairs)
    })
}

private func bridgeCanonicalContributionSnapshots(
    _ snapshots: [CompletedExecutionContributionSnapshot],
    snapshotSchemaVersion: Int
) -> BridgeCanonicalValue {
    .array(snapshots.sorted {
        if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
        if $0.goalId != $1.goalId { return $0.goalId.uuidString < $1.goalId.uuidString }
        return $0.assetId.uuidString < $1.assetId.uuidString
    }.map { snapshot in
        .object([
            ("amountInGoalCurrency", .string(bridgeCanonicalDecimalString(snapshot.amountInGoalCurrency))),
            ("assetId", .string(bridgeCanonicalUUID(snapshot.assetId))),
            ("assetAmount", .string(bridgeCanonicalDecimalString(snapshot.assetAmount))),
            ("assetCurrency", .string(snapshot.assetCurrency.uppercased())),
            ("exchangeRateUsed", .string(bridgeCanonicalDecimalString(snapshot.exchangeRateUsed))),
            ("goalId", .string(bridgeCanonicalUUID(snapshot.goalId))),
            ("goalCurrency", .string(snapshot.goalCurrency.uppercased())),
            ("source", .string(snapshot.source.rawValue))
        ] + bridgeCanonicalExecutionDate("timestamp", snapshot.timestamp, snapshotSchemaVersion: snapshotSchemaVersion))
    })
}

extension SnapshotManifest {
    fileprivate func bridgeCanonicalValue() -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("appModelSchemaVersion", .string(appModelSchemaVersion)),
            ("baseDatasetFingerprint", .string(baseDatasetFingerprint)),
            ("canonicalEncodingVersion", .string(canonicalEncodingVersion)),
            ("entityCounts", bridgeCanonicalEntityCounts(entityCounts)),
            ("exportedAt", .integer(bridgeCanonicalMilliseconds(exportedAt))),
            ("snapshotID", .string(bridgeCanonicalUUID(snapshotID))),
            ("snapshotSchemaVersion", .integer(Int64(snapshotSchemaVersion)))
        ])
    }
}

extension BridgeGoalSnapshot {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        var pairs: [(String, BridgeCanonicalValue)] = [
            ("currency", .string(currency)),
            ("deadline", .integer(bridgeCanonicalMilliseconds(deadline))),
            ("emoji", bridgeCanonicalNullableString(emoji)),
            ("goalDescription", bridgeCanonicalNullableString(goalDescription)),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("lifecycleStatusRawValue", .string(lifecycleStatusRawValue)),
            ("link", bridgeCanonicalNullableString(link)),
            ("name", .string(name)),
            ("recordState", .string(recordState.rawValue)),
            ("startDate", .integer(bridgeCanonicalMilliseconds(startDate))),
            ("targetAmount", .string(bridgeCanonicalDecimalString(targetAmount)))
        ]
        if snapshotSchemaVersion >= 2 {
            pairs.append(("completionSnapshotData", bridgeCanonicalNullableData(completionSnapshotData)))
        }
        if snapshotSchemaVersion >= BridgeCapabilityManifest.protectedPlanningSchemaVersion {
            pairs.append(("protectsMonthlyMinimum", .bool(protectsMonthlyMinimum == true)))
        }
        return bridgeCanonicalObject(pairs)
    }
}

extension BridgeAssetSnapshot {
    fileprivate func bridgeCanonicalValue() -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("address", bridgeCanonicalNullableString(address?.lowercased())),
            ("chainId", bridgeCanonicalNullableString(chainId?.lowercased())),
            ("currency", .string(currency.uppercased())),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("recordState", .string(recordState.rawValue))
        ])
    }
}

extension BridgeTransactionSnapshot {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("amount", .string(bridgeCanonicalDecimalString(amount))),
            ("assetId", bridgeCanonicalNullableUUID(assetId)),
            ("comment", bridgeCanonicalNullableString(comment)),
            ("counterparty", bridgeCanonicalNullableString(counterparty)),
            ("externalId", bridgeCanonicalNullableString(externalId)),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("recordState", .string(recordState.rawValue)),
            ("sourceRawValue", .string(sourceRawValue))
        ] + bridgeCanonicalExecutionDate("date", date, snapshotSchemaVersion: snapshotSchemaVersion))
    }
}

extension BridgeAssetAllocationSnapshot {
    fileprivate func bridgeCanonicalValue() -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("amount", .string(bridgeCanonicalDecimalString(amount))),
            ("assetId", bridgeCanonicalNullableUUID(assetId)),
            ("createdDate", .integer(bridgeCanonicalMilliseconds(createdDate))),
            ("goalId", bridgeCanonicalNullableUUID(goalId)),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("lastModifiedDate", .integer(bridgeCanonicalMilliseconds(lastModifiedDate))),
            ("recordState", .string(recordState.rawValue))
        ])
    }
}

extension BridgeAllocationHistorySnapshot {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("amount", .string(bridgeCanonicalDecimalString(amount))),
            ("assetId", bridgeCanonicalNullableUUID(assetId)),
            ("goalId", bridgeCanonicalNullableUUID(goalId)),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("monthLabel", .string(monthLabel)),
            ("recordState", .string(recordState.rawValue)),
            ("sourcePreviousAmount", bridgeCanonicalNullableDecimal(sourcePreviousAmount)),
            ("sourceTransactionId", bridgeCanonicalNullableUUID(sourceTransactionId))
        ] + bridgeCanonicalExecutionDate("timestamp", timestamp, snapshotSchemaVersion: snapshotSchemaVersion)
            + bridgeCanonicalExecutionDate("createdAt", createdAt, snapshotSchemaVersion: snapshotSchemaVersion))
    }
}

extension BridgeMonthlyPlanSnapshot {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        var pairs: [(String, BridgeCanonicalValue)] = [
            ("createdDate", .integer(bridgeCanonicalMilliseconds(createdDate))),
            ("currency", .string(currency)),
            ("customAmount", bridgeCanonicalNullableDecimal(customAmount)),
            ("executionRecordId", bridgeCanonicalNullableUUID(executionRecordId)),
            ("flexStateRawValue", .string(flexStateRawValue)),
            ("goalId", .string(bridgeCanonicalUUID(goalId))),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("isProtected", .bool(isProtected)),
            ("isSkipped", .bool(isSkipped)),
            ("lastModifiedDate", .integer(bridgeCanonicalMilliseconds(lastModifiedDate))),
            ("monthLabel", .string(monthLabel)),
            ("monthsRemaining", .integer(Int64(monthsRemaining))),
            ("recordState", .string(recordState.rawValue)),
            ("remainingAmount", .string(bridgeCanonicalDecimalString(remainingAmount))),
            ("requiredMonthly", .string(bridgeCanonicalDecimalString(requiredMonthly))),
            ("stateRawValue", .string(stateRawValue)),
            ("statusRawValue", .string(statusRawValue))
        ]
        if snapshotSchemaVersion >= BridgeCapabilityManifest.protectedPlanningSchemaVersion {
            pairs.append(("budgetSuggestedAmount", bridgeCanonicalNullableDecimal(budgetSuggestedAmount)))
            pairs.append(("isBudgetCalculatedZero", .bool(isBudgetCalculatedZero == true)))
            pairs.append(("protectedMonthContribution", bridgeCanonicalNullableDecimal(protectedMonthContribution)))
            pairs.append(("protectedMonthlyMinimum", bridgeCanonicalNullableDecimal(protectedMonthlyMinimum)))
            pairs.append(("protectedPlanningContextData", bridgeCanonicalNullableData(protectedPlanningContextData)))
        }
        return bridgeCanonicalObject(pairs)
    }
}

extension BridgeMonthlyExecutionRecordSnapshot {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        var pairs: [(String, BridgeCanonicalValue)] = [
            ("canUndoUntil", bridgeCanonicalNullableDate(canUndoUntil)),
            ("completedAt", bridgeCanonicalNullableDate(completedAt)),
            ("completedExecutionId", bridgeCanonicalNullableUUID(completedExecutionId)),
            ("completionEventIds", .array(completionEventIds.sorted { $0.uuidString < $1.uuidString }.map { .string(bridgeCanonicalUUID($0)) })),
            ("createdAt", .integer(bridgeCanonicalMilliseconds(createdAt))),
            ("goalIds", .array(goalIds.sorted { $0.uuidString < $1.uuidString }.map { .string(bridgeCanonicalUUID($0)) })),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("monthLabel", .string(monthLabel)),
            ("planIds", .array(planIds.sorted { $0.uuidString < $1.uuidString }.map { .string(bridgeCanonicalUUID($0)) })),
            ("recordState", .string(recordState.rawValue)),
            ("snapshotId", bridgeCanonicalNullableUUID(snapshotId)),
            ("statusRawValue", .string(statusRawValue))
        ]
        if snapshotSchemaVersion >= BridgeCapabilityManifest.protectedPlanningSchemaVersion,
           let protectedDraftContextData {
            pairs.append(("protectedDraftContextData", .string(protectedDraftContextData.base64EncodedString())))
        }
        return bridgeCanonicalObject(
            pairs + bridgeCanonicalExecutionDate("startedAt", startedAt, snapshotSchemaVersion: snapshotSchemaVersion)
        )
    }
}

extension BridgeCompletedExecutionSnapshot {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("completedAt", .integer(bridgeCanonicalMilliseconds(completedAt))),
            ("contributionSnapshots", bridgeCanonicalContributionSnapshots(
                contributionSnapshots, snapshotSchemaVersion: snapshotSchemaVersion
            )),
            ("exchangeRatesSnapshot", bridgeCanonicalExchangeRates(exchangeRatesSnapshot)),
            ("executionRecordId", .string(bridgeCanonicalUUID(executionRecordId))),
            ("goalSnapshots", bridgeCanonicalGoalSnapshots(goalSnapshots, snapshotSchemaVersion: snapshotSchemaVersion)),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("monthLabel", .string(monthLabel)),
            ("recordState", .string(recordState.rawValue))
        ])
    }
}

extension BridgeExecutionSnapshotPayload {
    fileprivate func bridgeCanonicalValue(snapshotSchemaVersion: Int) -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("capturedAt", .integer(bridgeCanonicalMilliseconds(capturedAt))),
            ("executionRecordId", .string(bridgeCanonicalUUID(executionRecordId))),
            ("goalSnapshots", bridgeCanonicalGoalSnapshots(goalSnapshots, snapshotSchemaVersion: snapshotSchemaVersion)),
            ("id", .string(bridgeCanonicalUUID(id))),
            ("recordState", .string(recordState.rawValue)),
            ("totalPlanned", .string(bridgeCanonicalDecimalString(totalPlanned)))
        ])
    }
}

extension BridgeCompletionEventSnapshot {
    fileprivate func bridgeCanonicalValue() -> BridgeCanonicalValue {
        bridgeCanonicalObject([
            ("completedAt", .integer(bridgeCanonicalMilliseconds(completedAt))),
            ("completionSnapshotId", .string(bridgeCanonicalUUID(completionSnapshotId))),
            ("createdAt", .integer(bridgeCanonicalMilliseconds(createdAt))),
            ("eventId", .string(bridgeCanonicalUUID(eventId))),
            ("executionRecordId", .string(bridgeCanonicalUUID(executionRecordId))),
            ("monthLabel", .string(monthLabel)),
            ("recordState", .string(recordState.rawValue)),
            ("sequence", .integer(Int64(sequence))),
            ("sourceDiscriminator", .string(sourceDiscriminator)),
            ("undoneAt", bridgeCanonicalNullableDate(undoneAt)),
            ("undoReason", bridgeCanonicalNullableString(undoReason))
        ])
    }
}

extension SnapshotEnvelope {
    func bridgeAppendixCanonicalData(forFingerprinting: Bool) -> Data {
        let normalized = forFingerprinting ? normalizedForFingerprinting() : normalizedForCanonicalEncoding()
        let snapshotSchemaVersion = normalized.manifest.snapshotSchemaVersion
        let value = BridgeCanonicalValue.object([
            ("manifest", normalized.manifest.bridgeCanonicalValue()),
            ("goals", .array(normalized.goals.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("assets", .array(normalized.assets.map { $0.bridgeCanonicalValue() })),
            ("transactions", .array(normalized.transactions.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("assetAllocations", .array(normalized.assetAllocations.map { $0.bridgeCanonicalValue() })),
            ("allocationHistories", .array(normalized.allocationHistories.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("monthlyPlans", .array(normalized.monthlyPlans.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("monthlyExecutionRecords", .array(normalized.monthlyExecutionRecords.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("completedExecutions", .array(normalized.completedExecutions.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("executionSnapshots", .array(normalized.executionSnapshots.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("completionEvents", .array(normalized.completionEvents.map { $0.bridgeCanonicalValue() }))
        ])
        return value.data
    }
}

extension SignedImportPackage {
    func bridgeAppendixCanonicalData(includePackageID: Bool, signatureValue: BridgeCanonicalValue?) -> Data {
        let normalizedEnvelope = snapshotEnvelope.normalizedForCanonicalEncoding()
        let snapshotSchemaVersion = normalizedEnvelope.manifest.snapshotSchemaVersion
        var pairs: [(String, BridgeCanonicalValue)] = []
        if includePackageID {
            pairs.append(("packageID", .string(packageID)))
        }
        pairs.append(("snapshotID", .string(bridgeCanonicalUUID(snapshotID))))
        pairs.append(("canonicalEncodingVersion", .string(canonicalEncodingVersion)))
        pairs.append(("baseDatasetFingerprint", .string(baseDatasetFingerprint)))
        pairs.append(("editedDatasetFingerprint", .string(editedDatasetFingerprint)))
        pairs.append(("snapshotEnvelope", .object([
            ("manifest", normalizedEnvelope.manifest.bridgeCanonicalValue()),
            ("goals", .array(normalizedEnvelope.goals.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("assets", .array(normalizedEnvelope.assets.map { $0.bridgeCanonicalValue() })),
            ("transactions", .array(normalizedEnvelope.transactions.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("assetAllocations", .array(normalizedEnvelope.assetAllocations.map { $0.bridgeCanonicalValue() })),
            ("allocationHistories", .array(normalizedEnvelope.allocationHistories.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("monthlyPlans", .array(normalizedEnvelope.monthlyPlans.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("monthlyExecutionRecords", .array(normalizedEnvelope.monthlyExecutionRecords.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("completedExecutions", .array(normalizedEnvelope.completedExecutions.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("executionSnapshots", .array(normalizedEnvelope.executionSnapshots.map {
                $0.bridgeCanonicalValue(snapshotSchemaVersion: snapshotSchemaVersion)
            })),
            ("completionEvents", .array(normalizedEnvelope.completionEvents.map { $0.bridgeCanonicalValue() }))
        ])))
        pairs.append(("signingKeyID", .string(signingKeyID)))
        pairs.append(("signedAt", .integer(bridgeCanonicalMilliseconds(signedAt))))
        if let signatureValue {
            pairs.append(("signature", signatureValue))
        }
        let value = BridgeCanonicalValue.object(pairs)
        return value.data
    }
}

private let bridgeCanonicalDecimalKeys: Set<String> = [
    "targetAmount",
    "amount",
    "amountInGoalCurrency",
    "assetAmount",
    "exchangeRateUsed",
    "requiredMonthly",
    "remainingAmount",
    "customAmount",
    "budgetSuggestedAmount",
    "protectedMonthContribution",
    "protectedMonthlyMinimum",
    "sourcePreviousAmount",
    "totalPlanned",
    "plannedAmount"
]

private let bridgeCanonicalDateKeys: Set<String> = [
    "canUndoUntil", "capturedAt", "completedAt", "createdAt", "createdDate", "date", "deadline", "exportedAt",
    "lastModifiedDate", "signedAt", "startDate", "startedAt", "timestamp", "undoneAt"
]

private let bridgeExactExecutionDateKeysByParent = [
    "allocationHistories": ["timestamp", "createdAt"],
    "contributionSnapshots": ["timestamp"],
    "contributionsAtGoalDeparture": ["timestamp"],
    "monthlyExecutionRecords": ["startedAt"],
    "preStartContributions": ["timestamp"],
    "transactions": ["date"]
]

private func bridgeDecodeExactExecutionDate(_ text: String) -> Date? {
    guard text.utf8.count <= 16, let bits = UInt64(text, radix: 16) else { return nil }
    let referenceSeconds = Double(bitPattern: bits)
    guard referenceSeconds.isFinite else { return nil }
    let date = Date(timeIntervalSinceReferenceDate: referenceSeconds)
    guard Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded()) != nil else { return nil }
    return date
}

func bridgeCanonicalFileDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        if let milliseconds = try? container.decode(Double.self) {
            return Date(timeIntervalSince1970: milliseconds / 1000)
        }
        if let bits = try? container.decode(String.self), let date = bridgeDecodeExactExecutionDate(bits) {
            return date
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Bridge timestamp.")
    }
    return decoder
}

private func bridgeNormalizeCanonicalJSONObject(
    _ value: Any,
    parentKey: String? = nil,
    snapshotSchemaVersion: Int
) throws -> Any {
    if let dictionary = value as? [String: Any] {
        if parentKey == "exchangeRatesSnapshot" {
            return dictionary.mapValues(bridgeDecodeCanonicalDecimal)
        }

        var normalized = try Dictionary(uniqueKeysWithValues: dictionary.map { key, child in
            (key, try bridgeNormalizeCanonicalJSONObject(
                child, parentKey: key, snapshotSchemaVersion: snapshotSchemaVersion
            ))
        })
        let usesLegacyFlexFlagsOnly = (1..<BridgeCapabilityManifest.protectedPlanningSchemaVersion)
            .contains(snapshotSchemaVersion)
        if parentKey == "goalSnapshots", usesLegacyFlexFlagsOnly || normalized["flexState"] == nil {
            normalized["flexState"] = bridgeInferredFlexState(
                isSkipped: normalized["isSkipped"] as? Bool == true,
                isProtected: normalized["isProtected"] as? Bool == true
            )
        }
        for key in bridgeExactExecutionDateKeysByParent[parentKey ?? "", default: []] {
            guard let marker = normalized.removeValue(forKey: key + "Exact") else { continue }
            guard snapshotSchemaVersion >= BridgeCapabilityManifest.protectedPlanningSchemaVersion,
                  let bits = marker as? String, let exact = bridgeDecodeExactExecutionDate(bits),
                  let milliseconds = normalized[key] as? NSNumber,
                  Double(bridgeCanonicalMilliseconds(exact)) == milliseconds.doubleValue,
                  exact != Date(timeIntervalSince1970: milliseconds.doubleValue / 1000) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: [], debugDescription: "Bridge timestamp \(key) has an invalid precision field."
                ))
            }
            normalized[key] = bits
        }
        return normalized
    }
    if let array = value as? [Any] {
        return try array.map {
            try bridgeNormalizeCanonicalJSONObject(
                $0, parentKey: parentKey, snapshotSchemaVersion: snapshotSchemaVersion
            )
        }
    }
    if let parentKey {
        if bridgeCanonicalDecimalKeys.contains(parentKey) { return bridgeDecodeCanonicalDecimal(value) }
        if bridgeCanonicalDateKeys.contains(parentKey), !(value is NSNull) {
            // Match the decoder's Date round trip before canonical encoding narrows to Int64.
            guard let milliseconds = value as? NSNumber,
                  Int64(exactly: (Date(timeIntervalSince1970: milliseconds.doubleValue / 1000)
                    .timeIntervalSince1970 * 1000).rounded()) != nil else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: [], debugDescription: "Bridge timestamp \(parentKey) is outside the supported range."
                ))
            }
        }
    }
    return value
}

private func bridgeDecodeCanonicalDecimal(_ value: Any) -> Any {
    guard let string = value as? String, let amount = Double(string), amount.isFinite else { return value }
    return amount
}

func bridgeNormalizedCanonicalDecodingData(_ data: Data) throws -> Data {
    try LocalBridgeFile.validateSize(data)
    let raw = try JSONSerialization.jsonObject(with: data)
    let root = raw as? [String: Any]
    let envelope = root?["snapshotEnvelope"] as? [String: Any] ?? root
    let manifest = envelope?["manifest"] as? [String: Any]
    let version = manifest?["snapshotSchemaVersion"] as? Int ?? 0
    let normalized = try bridgeNormalizeCanonicalJSONObject(raw, snapshotSchemaVersion: version)
    return try JSONSerialization.data(withJSONObject: normalized, options: [])
}
