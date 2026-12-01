import Foundation
import XCTest
@testable import CryptoSavingsTracker

final class ProtectedMonthlyAllocationSearchTests: XCTestCase {
    func testRoundedCurrencySearchFitsTwoGoals() throws {
        let a = goal("0.02", currency: "USD", rate: 40, deadline: "2026-02-05", protected: true)
        let b = goal("0.02", currency: "GBP", rate: 60, deadline: "2026-02-06")
        let problem = try problem([a, b])

        let schedule = problem.schedule(budget: 1)
        XCTAssertNil(schedule.conflict)
        XCTAssertEqual(amounts(for: a.id, in: schedule), [decimal("0.01"), decimal("0.01")])
        XCTAssertEqual(amounts(for: b.id, in: schedule), [decimal("0.01"), decimal("0.01")])
        XCTAssertEqual(schedule.payments.map(\.cost), [1, 1])
        XCTAssertEqual(problem.minimumBudget(), 1)
        XCTAssertNotNil(problem.schedule(budget: decimal("0.99")).conflict)
    }

    func testLimitedSearchDistinguishesUnverifiedScheduleFromInfeasibleSchedule() throws {
        let a = goal("0.02", currency: "USD", rate: 40, deadline: "2026-02-05", protected: true)
        let b = goal("0.02", currency: "GBP", rate: 60, deadline: "2026-02-06")
        let problem = try ProtectedMonthlyBudget(
            goals: [a, b], currency: "EUR", month: "2026-01", paymentDay: 5, now: date("2026-01-05"),
            searchTimeLimit: .zero
        )

        // Greedy fails at €1, but the exact search can verify it with time to run.
        let unresolved = problem.preview(budget: 1, firstOverrides: [:], firstSkippedGoalIDs: [])
        guard case .searchLimitReached? = unresolved.schedule.conflict?.reason else {
            return XCTFail("An interrupted search must be marked unverified")
        }
        XCTAssertNil(unresolved.schedule.conflict?.shortfall)
        XCTAssertNil(unresolved.minimum)
        XCTAssertNil(problem.minimumBudget())
        let estimated = problem.forecast()
        XCTAssertTrue(estimated.isEstimate)
        XCTAssertNil(estimated.conflict)
        XCTAssertEqual(amounts(for: a.id, in: estimated).reduce(0, +), decimal("0.02"))
        XCTAssertEqual(amounts(for: b.id, in: estimated).reduce(0, +), decimal("0.02"))
        let dashboardForecast = MinimumMonthlyBudgetForecast.fromProtectedSchedule(estimated, currency: "EUR")
        XCTAssertTrue(dashboardForecast.isEstimate)
        XCTAssertFalse(dashboardForecast.includesUrgentGoals)
        XCTAssertEqual(dashboardForecast.payments.map(\.amount.value), [2])

        let proven = problem.preview(budget: decimal("1.20"), firstOverrides: [:], firstSkippedGoalIDs: [])
        XCTAssertNil(proven.schedule.conflict)
        XCTAssertEqual(proven.schedule.payments.map(\.cost), [decimal("0.80"), decimal("1.20")])
    }

    func testForecastVerifiesIndividuallyRoundedMinimumsAtATightDeadline() throws {
        let protectedGoal = goal("6923.93", currency: "USD", rate: decimal("0.872345"),
                                 start: "2026-12-01", deadline: "2027-04-27", protected: true)
        let december = goal("27706.33", start: "2026-12-01", deadline: "2026-12-27")
        let january = goal("16895.90", start: "2026-12-01", deadline: "2027-01-27")
        let secondJanuary = goal("21840.68", start: "2026-12-01", deadline: "2027-01-27")
        let problem = try ProtectedMonthlyBudget(
            goals: [protectedGoal, december, january, secondJanuary], currency: "EUR", month: "2026-12",
            paymentDay: 25, now: date("2026-12-01")
        )

        let forecast = problem.forecast()

        // The €1,208.02 protected minimum must be paid on both dates, in addition to the three EUR goals.
        XCTAssertNil(forecast.conflict)
        XCTAssertFalse(forecast.isEstimate)
        XCTAssertEqual(forecast.payments.first?.cost, decimal("34429.48"))
        XCTAssertEqual(problem.minimumBudget(), decimal("34429.48"))
        guard case .insufficientBudget? = problem.schedule(budget: decimal("34429.47")).conflict?.reason else {
            return XCTFail("The lower budget must be proven insufficient")
        }
    }

    func testLongHorizonForecastReachesBothGoalDeadlines() throws {
        let long = goal("200000", deadline: "2038-08-28", protected: true)
        let ordinary = goal("50000", deadline: "2036-01-28")
        let problem = try problem([long, ordinary], month: "2026-12", today: "2026-12-05")

        let forecast = problem.forecast()

        XCTAssertNil(forecast.conflict)
        XCTAssertEqual(forecast.payments.count, 141)
        XCTAssertEqual(amounts(for: long.id, in: forecast).reduce(0, +), 200_000)
        XCTAssertEqual(amounts(for: ordinary.id, in: forecast).reduce(0, +), 50_000)
        let lastOrdinaryPayment = forecast.payments.last { payment in
            payment.lines.contains { $0.id == ordinary.id && $0.total > 0 }
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(lastOrdinaryPayment?.date), ordinary.deadline)
    }

    func testMinimumBudgetIsMonotoneWithProtectedPrefunding() throws {
        let a = goal("0.01", currency: "USD", rate: 4, deadline: "2026-03-05")
        let b = goal("0.11", deadline: "2026-03-06", protected: true)
        let c = goal("0.05", start: "2026-02-05", deadline: "2026-02-05")
        let problem = try problem([a, b, c])

        XCTAssertEqual(problem.minimumBudget(), decimal("0.07"))
        XCTAssertEqual(problem.forecast().payments.first?.cost, decimal("0.07"))
        for budget in [decimal("0.07"), decimal("0.08"), decimal("0.09")] {
            XCTAssertNil(problem.schedule(budget: budget).conflict, "Budget \(budget) should be feasible")
        }
        let firstEightCentPayment = try XCTUnwrap(problem.schedule(budget: decimal("0.08")).payments.first)
        XCTAssertEqual(firstEightCentPayment.lines.first { $0.id == a.id }?.total, 0)
        XCTAssertEqual(firstEightCentPayment.lines.first { $0.id == b.id }?.total, decimal("0.08"))
    }

    func testSearchKeepsTheManualFirstRow() throws {
        let a = goal("0.02", currency: "USD", rate: 40, deadline: "2026-02-05", protected: true)
        let b = goal("0.02", currency: "GBP", rate: 60, deadline: "2026-02-06")
        let problem = try problem([a, b])

        XCTAssertNotNil(problem.schedule(budget: 1, firstOverrides: [a.id: decimal("0.02")]).conflict)
        let schedule = problem.schedule(budget: 1, firstOverrides: [a.id: decimal("0.01")])
        XCTAssertNil(schedule.conflict)
        XCTAssertEqual(amounts(for: a.id, in: schedule), [decimal("0.01"), decimal("0.01")])
        XCTAssertEqual(amounts(for: b.id, in: schedule), [decimal("0.01"), decimal("0.01")])

        let exactFirst = [a.id: decimal("0.01"), b.id: decimal("0.01")]
        let minimum = try XCTUnwrap(problem.minimumBudget(firstOverrides: exactFirst))
        XCTAssertEqual(minimum, 1)
        XCTAssertEqual(minimum - decimal("0.99"), decimal("0.01"))
        XCTAssertEqual(problem.minimumBudget(firstOverrides: [a.id: decimal("0.02")]), decimal("1.20"))
    }

    func testActualOverpaymentReducesNextMinimum() throws {
        let original = goal("5000", deadline: "2026-10-05", protected: true)
        let january = try problem([original])
        XCTAssertEqual(january.forecast().payments.first?.lines.first?.minimum, 500)

        let afterContribution = goal("4050", deadline: "2026-10-05", protected: true)
        let february = try problem([afterContribution], month: "2026-02", today: "2026-02-05")
        XCTAssertEqual(february.forecast().payments.first?.lines.first?.minimum, 450)
    }

    func testRoundingUpNeverExceedsTheRemainingGoalBalance() throws {
        let goal = goal("100.01", deadline: "2026-03-05", protected: true)
        let forecast = try problem([goal]).forecast()

        XCTAssertNil(forecast.conflict)
        XCTAssertEqual(amounts(for: goal.id, in: forecast), ["33.34", "33.34", "33.33"].map(decimal))
    }

    func testFundingCannotUseBudgetBeforeTheGoalsStart() throws {
        let immediate = goal("1", deadline: "2026-01-05", protected: true)
        let later = (0..<3).map { _ in
            goal("666.67", start: "2026-02-05", deadline: "2026-03-05")
        }
        let problem = try problem([immediate] + later)

        XCTAssertNotNil(problem.schedule(budget: 1000).conflict)
        XCTAssertEqual(problem.minimumBudget(), decimal("1000.01"))
    }

    private func problem(
        _ goals: [ProtectedMonthlyBudget.GoalInput], month: String = "2026-01", today: String = "2026-01-05"
    ) throws -> ProtectedMonthlyBudget {
        try ProtectedMonthlyBudget(
            goals: goals, currency: "EUR", month: month, paymentDay: 5, now: date(today)
        )
    }

    private func goal(
        _ amount: String,
        currency: String = "EUR",
        rate: Decimal = 1,
        start: String = "2026-01-01",
        deadline: String,
        protected: Bool = false
    ) -> ProtectedMonthlyBudget.GoalInput {
        .init(
            id: UUID(), currency: currency, start: date(start), deadline: date(deadline),
            remaining: decimal(amount), isProtected: protected, credit: 0, rate: rate
        )
    }

    private func amounts(for id: UUID, in schedule: ProtectedMonthlyBudget.Schedule) -> [Decimal] {
        schedule.payments.compactMap { $0.lines.first { $0.id == id }?.total }
    }

    private func decimal(_ value: String) -> Decimal {
        Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))!
    }

    private func date(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: day + "T12:00:00Z")!
    }
}
