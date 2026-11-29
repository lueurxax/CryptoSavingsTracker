import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class MinimumMonthlyBudgetForecastTests: XCTestCase {
    func testRecalculatesAfterEarliestDeadlineAllocations() async throws {
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [
                .init(deadline: date("2027-04-05"), currency: "USD", targetAmount: 600, currentTotal: 0),
                .init(deadline: date("2027-02-05"), currency: "USD", targetAmount: 500, currentTotal: 0),
                .init(deadline: date("2027-01-05"), currency: "USD", targetAmount: 600, currentTotal: 0)
            ],
            currency: "USD",
            paymentDay: 5,
            referenceDate: date("2027-01-01"),
            fetchRate: unexpectedRate
        )

        XCTAssertEqual(forecast.payments.map(\.amount.value), [600, 500, 300, 300])
        XCTAssertEqual(forecast.payments.map(\.date), [
            date("2027-01-05"), date("2027-02-05"), date("2027-03-05"), date("2027-04-05")
        ])
        XCTAssertFalse(forecast.includesUrgentGoals)
    }

    func testCarriesForwardTheRoundedPayment() async throws {
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [.init(deadline: date("2027-03-05"), currency: "JPY", targetAmount: 100, currentTotal: 0)],
            currency: "JPY",
            paymentDay: 5,
            referenceDate: date("2027-01-01"),
            fetchRate: unexpectedRate
        )

        XCTAssertEqual(forecast.payments.map(\.amount.value), [34, 33, 33])
    }

    func testExactMinorUnitBalanceDoesNotRoundUpAgain() async throws {
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [.init(deadline: date("2027-01-05"), currency: "USD", targetAmount: 10, currentTotal: 9.93)],
            currency: "USD",
            paymentDay: 5,
            referenceDate: date("2027-01-01"),
            fetchRate: unexpectedRate
        )

        XCTAssertEqual(forecast.payments.map(\.amount.minorUnitValue), [7])
    }

    func testForecastContinuesThroughTheLastRequiredPayment() async throws {
        let deadline = date("2077-01-05")
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [.init(deadline: deadline, currency: "USD", targetAmount: 601, currentTotal: 0)],
            currency: "USD",
            paymentDay: 5,
            referenceDate: date("2027-01-01"),
            fetchRate: unexpectedRate
        )

        XCTAssertEqual(forecast.payments.count, 601)
        XCTAssertEqual(forecast.payments.last?.date, deadline)
        XCTAssertTrue(forecast.payments.allSatisfy { $0.amount.value == 1 })
    }

    func testNextPaymentIncludesUrgentBalances() async throws {
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [
                .init(deadline: date("2027-01-04"), currency: "USD", targetAmount: 50, currentTotal: 0),
                .init(deadline: date("2027-01-20"), currency: "USD", targetAmount: 50, currentTotal: 0),
                .init(deadline: date("2027-03-05"), currency: "USD", targetAmount: 90, currentTotal: 0)
            ],
            currency: "USD",
            paymentDay: 5,
            referenceDate: date("2027-01-05"),
            fetchRate: unexpectedRate
        )

        XCTAssertTrue(forecast.includesUrgentGoals)
        XCTAssertEqual(forecast.payments.map(\.date), [date("2027-01-05"), date("2027-02-05"), date("2027-03-05")])
        XCTAssertEqual(forecast.payments.map(\.amount.value), [100, 45, 45])
    }

    func testReusesRateAndIgnoresFundedGoals() async throws {
        var rateRequests = 0
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [
                .init(deadline: date("2027-01-05"), currency: "EUR", targetAmount: 100, currentTotal: 50),
                .init(deadline: date("2027-03-05"), currency: "eur", targetAmount: 35, currentTotal: 10),
                .init(deadline: date("2027-01-04"), currency: "GBP", targetAmount: 50, currentTotal: 50)
            ],
            currency: "usd",
            paymentDay: 5,
            referenceDate: date("2027-01-01")
        ) { source, target in
            XCTAssertEqual(source, "EUR")
            XCTAssertEqual(target, "USD")
            rateRequests += 1
            return 2
        }

        XCTAssertEqual(rateRequests, 1)
        XCTAssertEqual(forecast.payments.map(\.amount.value), [100, 25, 25])
        XCTAssertTrue(forecast.payments.allSatisfy { $0.amount.currency == "USD" })
        XCTAssertFalse(forecast.includesUrgentGoals)
    }

    func testFundedGoalsReturnAnEmptyForecast() async throws {
        let forecast = try await MinimumMonthlyBudgetForecast.calculate(
            goals: [
                .init(deadline: date("2027-01-01"), currency: "EUR", targetAmount: 14.56, currentTotal: 14.56),
                .init(deadline: date("2027-01-01"), currency: "GBP", targetAmount: 9.93, currentTotal: 10)
            ],
            currency: "USD",
            paymentDay: 5,
            referenceDate: date("2027-01-01"),
            fetchRate: unexpectedRate
        )

        XCTAssertTrue(forecast.payments.isEmpty)
        XCTAssertFalse(forecast.includesUrgentGoals)
    }

    func testUnavailableBalanceBlocksForecast() async {
        for currentTotal in [nil, .infinity, .nan] as [Double?] {
            await assertForecastFails {
                try await MinimumMonthlyBudgetForecast.calculate(
                    goals: [
                        .init(deadline: date("2027-01-05"), currency: "USD", targetAmount: 10, currentTotal: currentTotal)
                    ],
                    currency: "USD",
                    paymentDay: 5,
                    referenceDate: date("2027-01-01"),
                    fetchRate: unexpectedRate
                )
            }
        }
    }

    func testNonfiniteDeadlineBlocksForecastForAnOutstandingGoal() async {
        await assertForecastFails {
            try await MinimumMonthlyBudgetForecast.calculate(
                goals: [
                    .init(deadline: Date(timeIntervalSinceReferenceDate: .infinity),
                          currency: "USD", targetAmount: 10, currentTotal: 0)
                ],
                currency: "USD",
                paymentDay: 5,
                referenceDate: date("2027-01-01"),
                fetchRate: unexpectedRate
            )
        }
    }

    func testUnavailableExchangeRateBlocksForecast() async {
        let goals = [
            MinimumMonthlyBudgetForecast.GoalBalance(
                deadline: date("2027-01-05"), currency: "EUR", targetAmount: 50, currentTotal: 0
            )
        ]
        await assertForecastFails {
            try await MinimumMonthlyBudgetForecast.calculate(
                goals: goals,
                currency: "USD",
                paymentDay: 5,
                referenceDate: date("2027-01-01"),
                fetchRate: unexpectedRate
            )
        }
        await assertForecastFails {
            try await MinimumMonthlyBudgetForecast.calculate(
                goals: goals,
                currency: "USD",
                paymentDay: 5,
                referenceDate: date("2027-01-01")
            ) { _, _ in 0 }
        }
    }

    private struct UnexpectedRateRequest: Error {}

    private func assertForecastFails(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ calculate: () async throws -> MinimumMonthlyBudgetForecast
    ) async {
        do {
            _ = try await calculate()
            XCTFail("Expected the forecast calculation to throw", file: file, line: line)
        } catch {
            return
        }
    }

    private func unexpectedRate(_ source: String, _ target: String) async throws -> Double {
        throw UnexpectedRateRequest()
    }

    private func date(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: "\(day)T00:00:00Z")!
    }
}
