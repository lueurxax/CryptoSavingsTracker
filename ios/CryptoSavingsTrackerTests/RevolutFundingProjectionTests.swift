import Foundation
import Testing
@testable import CryptoSavingsTracker

struct RevolutFundingProjectionTests {
    private let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private let third = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    @Test func assignmentsSurviveBalanceDecline() throws {
        let assigned = [first: Int64(30_000), second: 20_000]
        let full = try #require(RevolutFundingProjection(balance: 65_000, reserve: 0, assignments: assigned))
        #expect(full.free == 15_000)
        #expect(full.funded == assigned)
        let reduced = try #require(RevolutFundingProjection(balance: 45_000, reserve: 0, assignments: assigned))
        #expect(reduced.funded == [first: 27_000, second: 18_000])
        #expect(reduced.shortfall == 5_000)
        #expect(reduced.free == 0)
    }

    @Test func reservesAndTiesUseExactMinorUnits() throws {
        let result = try #require(RevolutFundingProjection(
            balance: 15_000, reserve: 5_000, assignments: [third: 10_000, second: 10_000, first: 10_000]
        ))
        #expect(result.funded == [first: 3_334, second: 3_333, third: 3_333])
        #expect(result.free == 0)
        #expect(result.shortfall == 20_000)
    }

    @Test func unknownBalanceIsDistinctFromConfirmedZeroOrNegative() throws {
        let assigned = [first: Int64(100)]
        #expect(RevolutFundingProjection(balance: nil, reserve: 0, assignments: assigned) == nil)
        for balance in [Int64.zero, -1] {
            let result = try #require(RevolutFundingProjection(balance: balance, reserve: 0, assignments: assigned))
            #expect(result.funded[first] == 0)
            #expect(result.shortfall == 100)
        }
    }

    @Test func reserveShortfallRemainsVisibleWithNoActiveGoals() throws {
        let result = try #require(RevolutFundingProjection(balance: 2_000, reserve: 5_000, assignments: [:]))
        #expect(result.free == 0)
        #expect(result.shortfall == 3_000)
    }
}
