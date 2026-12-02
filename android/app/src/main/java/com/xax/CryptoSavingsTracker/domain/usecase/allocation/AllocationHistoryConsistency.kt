package com.xax.CryptoSavingsTracker.domain.usecase.allocation

import com.xax.CryptoSavingsTracker.domain.model.Allocation
import com.xax.CryptoSavingsTracker.domain.model.AllocationHistory
import kotlin.math.abs
import kotlin.math.max

private const val ATTRIBUTION_EPSILON = 1e-9

internal fun matchesLatestAllocationHistory(
    currentAllocations: List<Allocation>,
    allocationHistory: List<AllocationHistory>
): Boolean {
    val allocationsByKey = currentAllocations.groupBy { it.assetId to it.goalId }
    if (allocationsByKey.any { (_, values) -> values.size != 1 }) return false

    val latestHistoryByKey = allocationHistory
        .groupBy { it.assetId to it.goalId }
        .mapValues { (_, histories) ->
            histories.maxWith(compareBy<AllocationHistory>({ it.timestamp }, { it.createdAt }, { it.id }))
        }

    for ((key, allocations) in allocationsByKey) {
        val latest = latestHistoryByKey[key] ?: return false
        if (!amountsEqual(allocations.single().amount, latest.amount)) return false
    }
    return latestHistoryByKey.none { (key, latest) ->
        latest.amount > ATTRIBUTION_EPSILON && key !in allocationsByKey
    }
}

private fun amountsEqual(first: Double, second: Double): Boolean {
    val scale = max(1.0, max(abs(first), abs(second)))
    return abs(first - second) <= ATTRIBUTION_EPSILON * scale
}
