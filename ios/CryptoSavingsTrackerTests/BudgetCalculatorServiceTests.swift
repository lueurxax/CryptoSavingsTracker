//
//  BudgetCalculatorServiceTests.swift
//  CryptoSavingsTrackerTests
//

import Testing
import Foundation
@testable import CryptoSavingsTracker

@MainActor
struct BudgetCalculatorServiceTests {

    @Test("A verified protected preview does not wait for the exact minimum")
    func protectedPreviewReturnsVerifiedSchedulePromptly() async throws {
        let formatter = ISO8601DateFormatter()
        let january = try #require(formatter.date(from: "2026-01-05T12:00:00Z"))
        let february = try #require(formatter.date(from: "2026-02-05T12:00:00Z"))
        let exchange = MockExchangeRateService()
        exchange.setRate(from: "GBP", to: "EUR", rate: 2)
        exchange.setRate(from: "USD", to: "EUR", rate: 2)
        let service = BudgetCalculatorService(exchangeRateService: exchange, now: { january })
        let protected = Goal(name: "Protected", currency: "GBP", targetAmount: 10_000,
                             deadline: february, startDate: january)
        protected.protectsMonthlyMinimum = true
        let ordinary = Goal(name: "Ordinary", currency: "USD", targetAmount: 10_000.01,
                            deadline: february.addingTimeInterval(86_400), startDate: january)
        let entered = MoneyQuantizer.normalize(25_000, currency: "EUR", mode: .halfUp)

        let start = ContinuousClock.now
        let snapshot = await service.computeBudgetSnapshot(
            requestId: UUID(), goals: [protected, ordinary], enteredBudget: entered,
            goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: "2026-01", paymentDay: 5
        )

        #expect(start.duration(to: .now) < .seconds(5))
        #expect(snapshot.state == .readyFeasible)
        let plan = try #require(snapshot.plan)
        #expect(plan.schedule.count == 2)
        #expect(plan.schedule.allSatisfy { $0.contributions.reduce(0) { $0 + $1.amount } <= 25_000 })
        #expect(plan.schedule.first?.contributions.first?.protectedMinimum == 5_000)
    }

    @Test("Reduce target suggestion keeps goal currency")
    func reduceTargetSuggestionUsesGoalCurrency() async throws {
        let exchange = MockExchangeRateService()
        exchange.setRate(from: "EUR", to: "USD", rate: 2.0)

        let service = BudgetCalculatorService(exchangeRateService: exchange)
        let deadline = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "Euro Goal",
            currency: "EUR",
            targetAmount: 1000,
            currentTotal: 0,
            deadline: deadline
        )

        let feasibility = await service.checkFeasibility(
            goals: [goal],
            budget: 1000,
            currency: "USD"
        )

        #expect(feasibility.isFeasible == false)

        let reduceSuggestion = feasibility.suggestions.first { suggestion in
            if case .reduceTarget = suggestion { return true }
            return false
        }
        #expect(reduceSuggestion != nil)

        if case .reduceTarget(_, _, let target, let currency) = reduceSuggestion {
            #expect(currency == "EUR")
            #expect(target == 500)
        }
    }

    @Test("Snapshot minimum canonicalization rounds up for gating")
    func snapshotCanonicalizationRoundsUp() async throws {
        let exchange = MockExchangeRateService()
        let service = BudgetCalculatorService(exchangeRateService: exchange)
        let deadline = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "Goal",
            currency: "USD",
            targetAmount: 1000,
            currentTotal: 0,
            deadline: deadline
        )

        let entered = MoneyQuantizer.normalize(Decimal(string: "999.99")!, currency: "USD", mode: .halfUp)
        let snapshot = await service.computeBudgetSnapshot(
            requestId: UUID(),
            goals: [goal],
            enteredBudget: entered,
            goalsSignature: "sig",
            rateSnapshotId: nil
        )

        #expect(snapshot.minimumRequiredCanonical.value == Decimal(string: "1000"))
        #expect(snapshot.state == .blockedInfeasible)
    }

    @Test("Snapshot ignores legacy epsilon and accepts exact minimum at minor-unit precision")
    func snapshotAcceptsExactMinimum() async throws {
        let exchange = MockExchangeRateService()
        let service = BudgetCalculatorService(exchangeRateService: exchange)
        let deadline = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "Goal",
            currency: "USD",
            targetAmount: 1000,
            currentTotal: 0,
            deadline: deadline
        )

        let entered = MoneyQuantizer.normalize(Decimal(string: "1000.00")!, currency: "USD", mode: .halfUp)
        let snapshot = await service.computeBudgetSnapshot(
            requestId: UUID(),
            goals: [goal],
            enteredBudget: entered,
            goalsSignature: "sig",
            rateSnapshotId: nil
        )

        #expect(snapshot.state == .readyFeasible)
        #expect(snapshot.shortfallCanonical.minorUnitValue == 0)
    }

    @Test("Snapshot blocks Save when required FX rates are unavailable")
    func snapshotBlocksOnMissingRates() async throws {
        let exchange = MockExchangeRateService()
        exchange.shouldFail = true
        let service = BudgetCalculatorService(exchangeRateService: exchange)
        let deadline = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "EUR Goal",
            currency: "EUR",
            targetAmount: 1000,
            currentTotal: 0,
            deadline: deadline
        )

        let entered = MoneyQuantizer.normalize(Decimal(string: "2000.00")!, currency: "USD", mode: .halfUp)
        let snapshot = await service.computeBudgetSnapshot(
            requestId: UUID(),
            goals: [goal],
            enteredBudget: entered,
            goalsSignature: "sig",
            rateSnapshotId: nil
        )

        #expect(snapshot.state == .blockedRates)
        #expect(snapshot.plan == nil)
        #expect(snapshot.timeline.isEmpty)
        #expect(snapshot.affectedCurrencies == ["EUR"])
    }

    @Test("Snapshot reuses locked FX rates when rateSnapshotId is provided")
    func snapshotReusesLockedRates() async throws {
        let exchange = MockExchangeRateService()
        exchange.setRate(from: "EUR", to: "USD", rate: 1.0)

        let service = BudgetCalculatorService(exchangeRateService: exchange)
        let deadline = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "EUR Goal",
            currency: "EUR",
            targetAmount: 1000,
            currentTotal: 0,
            deadline: deadline
        )
        let entered = MoneyQuantizer.normalize(Decimal(string: "1500.00")!, currency: "USD", mode: .halfUp)

        let first = await service.computeBudgetSnapshot(
            requestId: UUID(),
            goals: [goal],
            enteredBudget: entered,
            goalsSignature: "sig",
            rateSnapshotId: nil
        )
        #expect(first.state == .readyFeasible)
        #expect(first.rateSnapshotId != nil)

        exchange.setRate(from: "EUR", to: "USD", rate: 2.0)

        let locked = await service.computeBudgetSnapshot(
            requestId: UUID(),
            goals: [goal],
            enteredBudget: entered,
            goalsSignature: "sig",
            rateSnapshotId: first.rateSnapshotId
        )
        #expect(locked.minimumRequiredCanonical == first.minimumRequiredCanonical)
        #expect(locked.state == first.state)

        let refreshed = await service.computeBudgetSnapshot(
            requestId: UUID(),
            goals: [goal],
            enteredBudget: entered,
            goalsSignature: "sig",
            rateSnapshotId: nil
        )
        #expect(refreshed.minimumRequiredCanonical.minorUnitValue > first.minimumRequiredCanonical.minorUnitValue)
        #expect(refreshed.state == .blockedInfeasible)
    }

    @Test("Schedule cache invalidates when a goal target changes")
    func scheduleCacheInvalidatesForChangedTarget() async {
        let exchange = MockExchangeRateService()
        let service = BudgetCalculatorService(exchangeRateService: exchange)
        let deadline = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "Mutable Goal",
            currency: "USD",
            targetAmount: 120,
            currentTotal: 0,
            deadline: deadline
        )

        let first = await service.generateSchedule(
            goals: [goal],
            budget: 60,
            currency: "USD"
        )
        #expect(first.goalRemainingById[goal.id] == 120)

        goal.targetAmount = 240
        let refreshed = await service.generateSchedule(
            goals: [goal],
            budget: 60,
            currency: "USD"
        )

        #expect(refreshed.goalRemainingById[goal.id] == 240)
    }

    @Test("Schedule cache invalidates when the configured payment day changes")
    func scheduleCacheInvalidatesForChangedPaymentDay() async throws {
        let exchange = MockExchangeRateService()
        let settings = MonthlyPlanningSettings()
        let originalPaymentDay = settings.paymentDay
        defer {
            settings.paymentDay = originalPaymentDay
        }

        settings.paymentDay = 1
        let service = BudgetCalculatorService(
            exchangeRateService: exchange,
            settings: settings
        )
        let deadline = Calendar.current.date(byAdding: .month, value: 4, to: Date()) ?? Date()
        let goal = TestHelpers.createGoal(
            name: "Payment Day Goal",
            currency: "USD",
            targetAmount: 120,
            currentTotal: 0,
            deadline: deadline
        )

        let first = await service.generateSchedule(
            goals: [goal],
            budget: 60,
            currency: "USD"
        )
        let firstPaymentDate = try #require(first.schedule.first?.paymentDate)

        settings.paymentDay = 28
        let refreshed = await service.generateSchedule(
            goals: [goal],
            budget: 60,
            currency: "USD"
        )
        let refreshedPaymentDate = try #require(refreshed.schedule.first?.paymentDate)

        #expect(firstPaymentDate != refreshedPaymentDate)
    }
}
