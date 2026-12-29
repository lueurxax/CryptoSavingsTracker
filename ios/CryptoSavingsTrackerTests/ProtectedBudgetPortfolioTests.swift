import Foundation
import XCTest
@testable import CryptoSavingsTracker

final class ProtectedBudgetPortfolioTests: XCTestCase {
    typealias Goal = ProtectedMonthlyBudget.GoalInput

    func testRoundingAtAnEarlyDeadlineDoesNotRequireSearchingTheLongTermGoals() throws {
        let euros = goal(0, "1000.12", by: "2027-01-14", protected: true, currency: "EUR", rate: 1.25)
        let pounds = goal(1, "3392.75", by: "2027-01-15", currency: "GBP", rate: 1.40)
        let later = (2..<13).map { goal($0, "12000", by: "2038-08-28") }
        let goals = [euros, pounds] + later
        let problem = try budget(goals)
        let preview = problem.preview(budget: 3000, firstOverrides: [:], firstSkippedGoalIDs: [])
        try check(preview.schedule, goals: goals)
        try check(problem.schedule(budget: 3000), goals: goals)
    }

    func testRoundedCurrencySplitDoesNotBacktrackThroughUnrelatedGoals() throws {
        let early = (0..<4).map { goal($0, "250", by: "2027-02-14") }
        let fx = goal(4, "1000", by: "2027-02-15", currency: "GBP", rate: 1.30)
        let later = (5..<12).map { goal($0, $0 == 11 ? "528.58" : "528.57", by: "2027-02-16") }
        let reserve = goal(12, "12000", by: "2027-11-14", protected: true)
        let goals = early + [fx] + later + [reserve]
        try check(budget(goals).schedule(budget: 3000), goals: goals)
    }

    func testIndividuallyRoundedProtectedMinimumsCanProveOneCentShortfall() throws {
        let early = (0..<12).map { goal($0, $0 == 11 ? "395.10" : "395.06", by: "2027-02-14") }
        let reserve = goal(12, "14814.72", by: "2027-11-14", protected: true, currency: "EUR", rate: 1.15)
        let problem = try budget(early + [reserve])
        let preview = problem.preview(budget: 3000, firstOverrides: [:], firstSkippedGoalIDs: [])
        XCTAssertEqual(preview.schedule.conflict?.shortfall, Decimal(string: "0.01"))
        XCTAssertEqual(preview.minimum, Decimal(string: "3000.01"))
    }

    func testFutureStartCanRequireEarlierPaymentsToProtectedGoals() throws {
        let reserves = (0..<4).map { goal($0, "3000", by: "2027-12-14", protected: true) }
        let later = (4..<12).map { goal($0, "250", by: "2027-02-14") }
        let january = goal(12, "2250", by: "2027-01-14", start: "2027-01-01")
        let goals = reserves + later + [january]
        let schedule = try budget(goals).schedule(budget: 3000)
        try check(schedule, goals: goals)
        XCTAssertEqual(schedule.payments.first?.lines.first { $0.id == january.id }?.total, 0)
    }

    private func check(_ schedule: ProtectedMonthlyBudget.Schedule, goals: [Goal]) throws {
        XCTAssertNil(schedule.conflict)
        let first = try XCTUnwrap(schedule.payments.first)
        XCTAssertEqual(first.date, date("2026-12-29"))
        XCTAssertEqual(schedule.payments.dropFirst().first?.date, date("2027-01-05"))
        let byID = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
        for payment in schedule.payments {
            XCTAssertLessThanOrEqual(payment.cost, 3000)
            for line in payment.lines where line.total > 0 {
                let goal = try XCTUnwrap(byID[line.id])
                XCTAssertGreaterThanOrEqual(line.total, line.minimum ?? 0)
                XCTAssertGreaterThanOrEqual(payment.date, goal.start)
                XCTAssertLessThanOrEqual(payment.date, goal.deadline)
                XCTAssertEqual(line.cost, MoneyQuantizer.normalize(line.total * goal.rate, currency: "USD", mode: .up).value)
            }
        }
        for goal in goals {
            let total = schedule.payments.reduce(Decimal.zero) { sum, payment in
                sum + (payment.lines.first { $0.id == goal.id }?.total ?? 0)
            }
            XCTAssertEqual(total, goal.remaining)
        }
    }

    private func date(_ label: String) -> Date {
        ISO8601DateFormatter().date(from: label + "T00:00:00Z")!
    }

    private func budget(_ goals: [Goal]) throws -> ProtectedMonthlyBudget {
        try ProtectedMonthlyBudget(goals: goals, currency: "USD", month: "2026-12", paymentDay: 5,
                                   now: date("2026-12-29"), includeLatePayment: true)
    }

    private func goal(
        _ id: Int, _ amount: String, by deadline: String, start: String = "2026-12-01",
        protected: Bool = false, currency: String = "USD", rate: Decimal = 1
    ) -> Goal {
        Goal(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", id))!,
             currency: currency, start: date(start), deadline: date(deadline), remaining: Decimal(string: amount)!,
             isProtected: protected, credit: 0, rate: rate)
    }
}
