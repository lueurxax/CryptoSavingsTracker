package com.xax.CryptoSavingsTracker.domain.usecase.execution

import com.xax.CryptoSavingsTracker.domain.model.ExecutionSnapshot

internal fun executionSnapshotFixture(executionRecordId: String, startedAt: Long) = ExecutionSnapshot(
    id = "snapshot-1",
    executionRecordId = executionRecordId,
    goalId = "goal-1",
    goalName = "USD goal",
    currency = "USD",
    targetAmount = 100.0,
    currentTotalAtStart = 0.0,
    requiredAmount = 100.0,
    isProtected = false,
    isSkipped = false,
    customAmount = null,
    createdAtMillis = startedAt
)
