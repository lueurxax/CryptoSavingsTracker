import Foundation
import XCTest
@testable import CryptoSavingsTracker

final class LateMonthlyPaymentTests: XCTestCase {
    func testLateDecemberPaymentCountsCreditOnceAndKeepsJanuaryAndFebruaryOnSchedule() throws {
        let reserve = goal(260, credit: 40, deadline: "2027-02-05")
        for day in ["2026-12-27", "2026-12-29", "2026-12-30", "2026-12-31"] {
            let problem = try lateBudget([reserve], today: day)
            let schedule = problem.schedule(budget: 100)
            let dates = [day, "2027-01-05", "2027-02-05"].map(date)
            XCTAssertNil(schedule.conflict)
            XCTAssertEqual(schedule.payments.map(\.date), dates)
            XCTAssertEqual(schedule.payments.flatMap(\.lines).map(\.credit), [40, 0, 0])
            XCTAssertEqual(schedule.payments.flatMap(\.lines).compactMap(\.minimum), [100, 100, 100])
            XCTAssertEqual(schedule.payments.flatMap(\.lines).map(\.remainingAfterPayment), [200, 100, 0])
            XCTAssertEqual(problem.minimumBudget(), 100)
            XCTAssertEqual(problem.forecast().payments.map(\.date), dates)
        }
    }

    func testDeadlineBeforeNextRegularPaymentRequiresFullBalanceToday() throws {
        let problem = try lateBudget([goal(240, deadline: "2027-01-04")])
        let preview = problem.preview(budget: 200, firstOverrides: [:], firstSkippedGoalIDs: [])
        XCTAssertEqual(preview.minimum, 240)
        XCTAssertEqual(preview.schedule.conflict?.shortfall, 40)
        XCTAssertEqual(preview.schedule.conflict?.date, date("2026-12-31"))
    }

    func testLatePaymentCannotFundAnAlreadyMissedDeadline() throws {
        let reserve = goal(100, deadline: "2026-12-30")
        let problem = try lateBudget([reserve])
        XCTAssertNil(problem.minimumBudget())
        XCTAssertEqual(problem.schedule(budget: 100).conflict?.goalIDs, [reserve.id])
    }

    func testExactSearchCanSplitRoundedAmountsAcrossLateAndRegularPayments() throws {
        let amount = Decimal(2) / 100
        let reserve = goal(amount, deadline: "2027-01-05", rate: 40)
        let ordinary = goal(amount, deadline: "2027-01-06", rate: 60, protected: false)
        let problem = try lateBudget([reserve, ordinary])
        let schedule = problem.schedule(budget: 1)
        XCTAssertNil(schedule.conflict)
        XCTAssertEqual(schedule.payments.map(\.date), [date("2026-12-31"), date("2027-01-05")])
        XCTAssertEqual(schedule.payments.map(\.cost), [1, 1])
        XCTAssertEqual(problem.minimumBudget(), 1)
    }

    func testLatePaymentIsOptInAndDoesNotMoveAnUpcomingPayment() throws {
        let reserve = goal(200, credit: 40, deadline: "2027-02-05")
        let regular = try ProtectedMonthlyBudget(
            goals: [reserve], currency: "EUR", month: "2026-12", paymentDay: 5, now: date("2026-12-31")
        )
        XCTAssertEqual(regular.firstDate, date("2027-01-05"))
        XCTAssertEqual(regular.forecast().payments.map(\.cost), [100, 100])
        let beforePayment = try lateBudget([reserve], today: "2026-12-04")
        XCTAssertEqual(beforePayment.firstDate, date("2026-12-05"))
        XCTAssertEqual(beforePayment.minimumBudget(), 80)
    }

    private func lateBudget(
        _ goals: [ProtectedMonthlyBudget.GoalInput], today: String = "2026-12-31"
    ) throws -> ProtectedMonthlyBudget {
        try ProtectedMonthlyBudget(
            goals: goals, currency: "EUR", month: "2026-12", paymentDay: 5,
            now: date(today).addingTimeInterval(86_399), includeLatePayment: true
        )
    }

    private func goal(
        _ remaining: Decimal, credit: Decimal = 0, deadline: String, rate: Decimal = 1, protected: Bool = true
    ) -> ProtectedMonthlyBudget.GoalInput {
        .init(
            id: UUID(), currency: "USD", start: date("2026-12-01"), deadline: date(deadline),
            remaining: remaining, isProtected: protected, credit: credit, rate: rate
        )
    }

    private func date(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: day + "T00:00:00Z")!
    }
}
