import Foundation

/// All amounts in a goal row use that goal's currency. Only its cost uses the budget currency.
struct ProtectedMonthlyBudget: Sendable {
    struct GoalInput: Sendable {
        let id: UUID
        let currency: String
        let start: Date
        let deadline: Date
        let remaining: Decimal
        let isProtected: Bool
        let credit: Decimal
        let rate: Decimal
    }

    struct Line: Sendable {
        let id: UUID
        let total: Decimal
        let minimum: Decimal?
        let credit: Decimal
        let cost: Decimal
        let remainingAfterPayment: Decimal
    }

    struct Payment: Sendable {
        let date: Date
        let lines: [Line]
        var cost: Decimal { lines.reduce(0) { $0 + $1.cost } }
    }

    struct Conflict: Sendable {
        enum Reason: Sendable {
            case noPaymentDate
            case invalidFixedAmount
            case insufficientBudget(shortfall: Decimal)
            case searchLimitReached
            case cancelled
        }

        let date: Date
        let goalIDs: [UUID]
        let reason: Reason

        /// Nil means that a budget increase alone cannot repair this conflict.
        var shortfall: Decimal? {
            guard case .insufficientBudget(let amount) = reason else { return nil }
            return amount
        }
    }

    struct Schedule: Sendable {
        var payments: [Payment] = []
        var conflict: Conflict?
        var isEstimate = false
    }

    struct SearchLimitReached: LocalizedError {
        var errorDescription: String? { "The schedule check timed out. Try again or review the amounts and deadlines." }
    }

    private struct GoalState: Sendable {
        let goal: GoalInput
        let firstDate: Date
        let deadline: Date
        let scale: Decimal
        let minorUnits: Int
        var remaining: Decimal
    }

    private struct FeasibleBudget {
        let budget: Decimal
        let payments: ArraySlice<Payment>
    }

    private enum MinimumBudgetResult {
        case exact(FeasibleBudget)
        case estimate(FeasibleBudget)

        var exactBudget: Decimal? {
            guard case .exact(let result) = self else { return nil }
            return result.budget
        }
    }

    private let calendar = PlanningMonthContract.storageCalendar
    private let budgetScale: Decimal
    private let goals: [GoalState]
    private let budgetMinorUnits: Int
    private let firstPayment: Date
    private let firstScheduledPayment: Date
    private let includesCredit: Bool
    private let searchTimeLimit: Duration

    init(
        goals: [GoalInput], currency: String, month: String, paymentDay: Int, now: Date,
        includeLatePayment: Bool = false,
        searchTimeLimit: Duration = .seconds(2)
    ) throws {
        self.searchTimeLimit = searchTimeLimit
        budgetMinorUnits = MoneyQuantizer.minorUnits(for: currency)
        budgetScale = MoneyQuantizer.decimalScale(budgetMinorUnits)
        firstScheduledPayment = try PlanningMonthContract.nextPaymentDate(
            in: month, paymentDay: paymentDay, now: now
        )
        firstPayment = includeLatePayment
            ? try PlanningMonthContract.draftPaymentDate(in: month, paymentDay: paymentDay, now: now)
            : firstScheduledPayment
        includesCredit = month == PlanningMonthContract.storageLabel(for: now)
            && month == PlanningMonthContract.storageLabel(for: firstPayment)
        let calendar = PlanningMonthContract.storageCalendar
        self.goals = goals.map { goal in
            let units = MoneyQuantizer.minorUnits(for: goal.currency)
            return GoalState(
                goal: goal,
                firstDate: calendar.startOfDay(for: goal.start),
                deadline: calendar.startOfDay(for: goal.deadline),
                scale: MoneyQuantizer.decimalScale(units),
                minorUnits: units,
                remaining: MoneyQuantizer.normalize(max(0, goal.remaining), currency: goal.currency, mode: .halfUp).value
            )
        }.sorted {
            if $0.deadline == $1.deadline { return $0.goal.id.uuidString < $1.goal.id.uuidString }
            return $0.deadline < $1.deadline
        }
    }

    var firstDate: Date { firstPayment }

    // A late payment adds one date before the regular schedule. It never changes the recurring day.
    private func followingPayment(after date: Date) -> Date? {
        date < firstScheduledPayment ? firstScheduledPayment : PlanningMonthContract.addingOneMonth(to: date)
    }

    private func paymentCount(from date: Date, through deadline: Date) -> Int {
        guard date <= deadline else { return 0 }
        let regularStart = max(date, firstScheduledPayment)
        guard regularStart <= deadline else { return 1 }
        let months = calendar.dateComponents([.month], from: regularStart, to: deadline).month ?? 0
        return months + 1 + (date < regularStart ? 1 : 0)
    }

    static func decimal(_ value: Double) -> Decimal {
        Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) ?? .nan
    }

    static func minimum(remaining: Decimal, credit: Decimal, periods: Int, currency: String) -> Decimal {
        minimum(remaining: remaining, credit: credit, periods: periods, minorUnits: MoneyQuantizer.minorUnits(for: currency))
    }

    private static func minimum(remaining: Decimal, credit: Decimal, periods: Int, minorUnits: Int) -> Decimal {
        guard periods > 0 else { return 0 }
        return round((remaining + credit) / Decimal(periods), .up, minorUnits: minorUnits)
    }

    func schedule(
        budget: Decimal?,
        firstOverrides: [UUID: Decimal] = [:],
        firstSkippedGoalIDs: Set<UUID> = [],
        allocateFirstSurplus: Bool = true
    ) -> Schedule {
        solve(
            budget: budget, remaining: goals, date: firstPayment, initial: true,
            overrides: firstOverrides, firstSkippedGoalIDs: firstSkippedGoalIDs,
            allocateFirstSurplus: allocateFirstSurplus, deadline: .now + searchTimeLimit
        )
    }

    func minimumBudget(firstOverrides: [UUID: Decimal] = [:], firstSkippedGoalIDs: Set<UUID> = []) -> Decimal? {
        minimumBudgetSchedule(
            remaining: goals, date: firstPayment, initial: true,
            overrides: firstOverrides, firstSkippedGoalIDs: firstSkippedGoalIDs, deadline: .now + searchTimeLimit
        )?.exactBudget
    }

    func preview(
        budget: Decimal, firstOverrides: [UUID: Decimal], firstSkippedGoalIDs: Set<UUID>
    ) -> (schedule: Schedule, minimum: Decimal?) {
        let deadline = ContinuousClock.now + searchTimeLimit
        let schedule = solve(
            budget: budget, remaining: goals, date: firstPayment, initial: true,
            overrides: firstOverrides, firstSkippedGoalIDs: firstSkippedGoalIDs, deadline: deadline
        )
        // The entered schedule is already a witness. The exact lower budget is only used
        // to offer an alternative when the entered budget is proven insufficient.
        guard case .insufficientBudget? = schedule.conflict?.reason else { return (schedule, nil) }
        let minimum = minimumBudgetSchedule(
            remaining: goals, date: firstPayment, initial: true,
            overrides: firstOverrides, firstSkippedGoalIDs: firstSkippedGoalIDs, deadline: deadline
        )?.exactBudget
        return (schedule, minimum)
    }

    func forecast() -> Schedule {
        var result = Schedule()
        var state = goals
        var date = firstPayment
        var initial = true
        var feasibleSuffix: FeasibleBudget?
        // A forecast can have many easy months, but one hard search cannot consume the entire forecast.
        let forecastDeadline = ContinuousClock.now + searchTimeLimit * 3
        while state.contains(where: { $0.remaining > 0 }) || (initial && hasCredit) {
            if Task.isCancelled { return cancelledSchedule(at: date, remaining: state) }
            let deadline = min(forecastDeadline, .now + searchTimeLimit)
            guard let minimum = minimumBudgetSchedule(
                remaining: state, date: date, initial: initial, deadline: deadline,
                feasibleUpperBound: feasibleSuffix, allowEstimate: true
            ) else {
                if Task.isCancelled { return cancelledSchedule(at: date, remaining: state) }
                if ContinuousClock.now >= deadline {
                    result.conflict = Conflict(date: date, goalIDs: [], reason: .searchLimitReached)
                } else {
                    result.conflict = simulate(
                        budget: nil, remaining: state, date: date, initial: initial, overrides: [:]
                    ).conflict
                }
                break
            }
            switch minimum {
            case .exact(let feasible):
                guard let next = feasible.payments.first,
                      let followingDate = followingPayment(after: date) else { return result }
                result.payments.append(next)
                for (index, row) in next.lines.enumerated() { state[index].remaining = row.remainingAfterPayment }
                // The rest of the verified schedule can fund the next month's remaining balances.
                feasibleSuffix = FeasibleBudget(budget: feasible.budget, payments: feasible.payments.dropFirst())
                initial = false
                date = followingDate
            case .estimate(let feasible):
                result.payments.append(contentsOf: feasible.payments)
                result.isEstimate = true
                return result
            }
        }
        return result
    }

    private var hasCredit: Bool { includesCredit && goals.contains { $0.goal.credit > 0 } }

    private func minimumBudgetSchedule(
        remaining: [GoalState], date: Date, initial: Bool,
        overrides: [UUID: Decimal] = [:], firstSkippedGoalIDs: Set<UUID> = [], deadline: ContinuousClock.Instant,
        feasibleUpperBound: FeasibleBudget? = nil, allowEstimate: Bool = false
    ) -> MinimumBudgetResult? {
        guard !Task.isCancelled, allowEstimate || ContinuousClock.now < deadline else { return nil }
        var witness: FeasibleBudget
        if let feasibleUpperBound {
            witness = feasibleUpperBound
        } else {
            // Paying every active balance on its first available date gives a feasible upper bound.
            let maximum = remaining.reduce(Decimal.zero) {
                $0 + cost($1.remaining + credit(for: $1, initial: initial), at: $1.goal.rate)
            }
            guard !maximum.isNaN, maximum >= 0, maximum * budgetScale < Decimal(Int64.max) else { return nil }
            let schedule = solve(
                budget: maximum, remaining: remaining, date: date, initial: initial,
                overrides: overrides, firstSkippedGoalIDs: firstSkippedGoalIDs, deadline: deadline
            )
            guard schedule.conflict == nil else { return nil }
            witness = FeasibleBudget(budget: maximum, payments: schedule.payments[...])
        }
        guard !Task.isCancelled else { return nil }
        guard ContinuousClock.now < deadline else { return allowEstimate ? .estimate(witness) : nil }
        // Each deadline prefix must fit the dates up to that deadline. A goal's total
        // converted cost is an optimistic bound even when its monthly costs round up individually.
        var cumulativeCost = Decimal.zero
        var lower: Int64 = 0
        for goal in remaining {
            cumulativeCost += cost(goal.remaining + credit(for: goal, initial: initial), at: goal.goal.rate)
            let periods = max(1, paymentCount(from: date, through: goal.deadline))
            let average = Self.round(cumulativeCost * budgetScale / Decimal(periods), .up)
            lower = max(lower, NSDecimalNumber(decimal: average).int64Value)
        }
        var upper = NSDecimalNumber(decimal: witness.budget * budgetScale).int64Value
        guard lower <= upper else { return allowEstimate ? .estimate(witness) : nil }
        if lower < upper {
            let budget = Decimal(lower) / budgetScale
            let atLowerBound = simulate(
                budget: budget, remaining: remaining, date: date, initial: initial, overrides: overrides,
                firstSkippedGoalIDs: firstSkippedGoalIDs
            )
            if atLowerBound.conflict == nil {
                return .exact(FeasibleBudget(budget: budget, payments: atLowerBound.payments[...]))
            }
        }
        while lower < upper {
            guard !Task.isCancelled else { return nil }
            guard ContinuousClock.now < deadline else { return allowEstimate ? .estimate(witness) : nil }
            let middle = lower + (upper - lower) / 2
            let budget = Decimal(middle) / budgetScale
            let candidate = solve(
                budget: budget, remaining: remaining, date: date, initial: initial,
                overrides: overrides, firstSkippedGoalIDs: firstSkippedGoalIDs, deadline: deadline
            )
            if Task.isCancelled { return nil }
            if case .searchLimitReached? = candidate.conflict?.reason {
                return allowEstimate ? .estimate(witness) : nil
            }
            if candidate.conflict == nil {
                upper = middle
                witness = FeasibleBudget(budget: budget, payments: candidate.payments[...])
            } else {
                lower = middle + 1
            }
        }
        return .exact(witness)
    }

    private func solve(
        budget: Decimal?, remaining: [GoalState], date: Date, initial: Bool,
        overrides: [UUID: Decimal], firstSkippedGoalIDs: Set<UUID> = [], allocateFirstSurplus: Bool = true,
        deadline: ContinuousClock.Instant
    ) -> Schedule {
        let greedy = simulate(
            budget: budget, remaining: remaining, date: date, initial: initial, overrides: overrides,
            firstSkippedGoalIDs: firstSkippedGoalIDs, allocateFirstSurplus: allocateFirstSurplus
        )
        // A failure before any surplus was allocated cannot be repaired by changing earlier payments.
        guard !Task.isCancelled, greedy.conflict != nil, !greedy.payments.isEmpty, let budget, allocateFirstSurplus else {
            return greedy
        }
        if let feasible = feasibleSchedule(
            budget: budget, remaining: remaining, date: date, initial: initial,
            overrides: overrides, firstSkippedGoalIDs: firstSkippedGoalIDs,
            conflictMonth: greedy.payments.count, deadline: deadline
        ) { return feasible }
        if Task.isCancelled { return cancelledSchedule(at: date, remaining: remaining) }
        guard ContinuousClock.now < deadline else {
            return Schedule(
                payments: greedy.payments,
                conflict: Conflict(date: date, goalIDs: [], reason: .searchLimitReached)
            )
        }
        return greedy
    }

    private func simulate(
        budget: Decimal?, remaining: [GoalState], date: Date, initial: Bool,
        overrides: [UUID: Decimal], firstSkippedGoalIDs: Set<UUID> = [], allocateFirstSurplus: Bool = true
    ) -> Schedule {
        var result = Schedule()
        var state = remaining
        var date = date
        var initial = initial
        while state.contains(where: { $0.remaining > 0 })
            || (initial && (hasCredit || !overrides.isEmpty || !firstSkippedGoalIDs.isEmpty)) {
            if Task.isCancelled { return cancelledSchedule(at: date, remaining: state) }
            let missed = state.filter { $0.remaining > 0 && max($0.firstDate, date) > $0.deadline }
            if !missed.isEmpty {
                result.conflict = Conflict(date: date, goalIDs: missed.map(\.goal.id), reason: .noPaymentDate)
                break
            }
            let nextDate = followingPayment(after: date)
            var lines: [Line] = []
            var fixed: Set<UUID> = []
            for input in state {
                let goal = input.goal
                let credit = self.credit(for: input, initial: initial)
                let eligible = date >= input.firstDate && date <= input.deadline
                let periodCount = eligible ? paymentCount(from: date, through: input.deadline) : 0
                let minimum = goal.isProtected
                    ? Self.minimum(remaining: input.remaining, credit: credit, periods: periodCount, minorUnits: input.minorUnits) : nil
                let due = eligible && (nextDate.map { $0 > input.deadline } ?? true)
                let required = credit + (due ? input.remaining : min(input.remaining, max(0, (minimum ?? 0) - credit)))
                let legacyTarget = initial && !allocateFirstSurplus && !goal.isProtected && eligible
                    ? Self.minimum(remaining: input.remaining, credit: credit, periods: periodCount, minorUnits: input.minorUnits) : 0
                var total = min(input.remaining + credit, max(required, legacyTarget))
                if initial, let normalized = fixedFirstAmount(
                    for: input, credit: credit, overrides: overrides, firstSkippedGoalIDs: firstSkippedGoalIDs
                ) {
                    guard !normalized.isNaN, normalized >= required, normalized <= credit + (eligible ? input.remaining : 0) else {
                        result.conflict = Conflict(date: date, goalIDs: [goal.id], reason: .invalidFixedAmount)
                        return result
                    }
                    fixed.insert(goal.id)
                    total = normalized
                }
                lines.append(Line(id: goal.id, total: total, minimum: minimum, credit: credit,
                                  cost: cost(total, at: goal.rate), remainingAfterPayment: input.remaining - (total - credit)))
            }

            let requiredCost = lines.reduce(Decimal.zero) { $0 + $1.cost }
            if let budget, requiredCost > budget {
                result.conflict = Conflict(
                    date: date, goalIDs: lines.filter { $0.total > 0 }.map(\.id),
                    reason: .insufficientBudget(shortfall: requiredCost - budget)
                )
                break
            }
            var budgetLeft = budget.map { $0 - requiredCost }
            for (index, input) in state.enumerated() {
                if initial && !allocateFirstSurplus { break }
                let row = lines[index]
                guard !fixed.contains(row.id), date >= input.firstDate, date <= input.deadline else { continue }
                let maximum = row.total + row.remainingAfterPayment
                let total = budgetLeft.map {
                    min(maximum, roundedDown((row.cost + $0) / input.goal.rate, scale: input.scale))
                } ?? maximum
                guard total > row.total else { continue }
                let newCost = cost(total, at: input.goal.rate)
                if let available = budgetLeft { budgetLeft = available - (newCost - row.cost) }
                lines[index] = Line(id: row.id, total: total, minimum: row.minimum, credit: row.credit,
                                    cost: newCost, remainingAfterPayment: maximum - total)
            }

            result.payments.append(Payment(date: date, lines: lines))
            for (index, line) in lines.enumerated() { state[index].remaining = line.remainingAfterPayment }
            guard let nextDate, nextDate > date else { break }
            date = nextDate
            initial = false
        }
        return result
    }

    private func cancelledSchedule(at date: Date, remaining: [GoalState]) -> Schedule {
        Schedule(conflict: Conflict(
            date: date, goalIDs: remaining.filter { $0.remaining > 0 }.map(\.goal.id), reason: .cancelled
        ))
    }

    private func credit(for input: GoalState, initial: Bool) -> Decimal {
        guard initial && includesCredit else { return 0 }
        return Self.round(max(0, input.goal.credit), .plain, minorUnits: input.minorUnits)
    }

    private func fixedFirstAmount(
        for input: GoalState, credit: Decimal, overrides: [UUID: Decimal], firstSkippedGoalIDs: Set<UUID>
    ) -> Decimal? {
        if !input.goal.isProtected && firstSkippedGoalIDs.contains(input.goal.id) { return credit }
        return overrides[input.goal.id].map {
            Self.round($0, .plain, minorUnits: input.minorUnits)
        }
    }

    private func feasibleSchedule(
        budget: Decimal, remaining: [GoalState], date: Date, initial: Bool,
        overrides: [UUID: Decimal], firstSkippedGoalIDs: Set<UUID>,
        conflictMonth: Int, deadline: ContinuousClock.Instant
    ) -> Schedule? {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
        let lastDeadline = remaining.filter { $0.remaining > 0 }.map(\.deadline).max() ?? date
        var dates = [date]
        while let last = dates.last, let next = followingPayment(after: last),
              next > last, next <= lastDeadline {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            dates.append(next)
        }
        var funding: [FundingGoal] = []
        for input in remaining {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            let credit = self.credit(for: input, initial: initial)
            let paymentMonths = dates.indices.filter { dates[$0] >= input.firstDate && dates[$0] <= input.deadline }
            let months = paymentMonths.first.map { $0..<($0 + paymentMonths.count) } ?? (0..<0)
            guard input.remaining == 0 || !months.isEmpty else { return nil }
            let fixed = initial ? fixedFirstAmount(
                for: input, credit: credit, overrides: overrides, firstSkippedGoalIDs: firstSkippedGoalIDs
            ) : nil
            funding.append(FundingGoal(
                months: months, target: (input.remaining + credit) * input.scale, credit: credit * input.scale,
                fixedFirst: fixed.map { $0 * input.scale }, isProtected: input.goal.isProtected,
                rate: input.goal.rate * budgetScale / input.scale
            ))
        }
        // A tight early deadline should not require branching over every cent for years
        // after it. Solve just through the conflict, then verify the entire suffix.
        let capacity = Self.round(budget * budgetScale, .down)
        let horizon = min(conflictMonth + 1, dates.count)
        let search = FundingSearch(monthCount: horizon, goals: funding, budget: capacity, deadline: deadline)
        guard let solution = search.solve() else { return nil }
        let prefix = payments(from: solution, remaining: remaining, funding: funding, dates: dates)
        guard horizon < dates.count, let last = prefix.payments.last else { return prefix }

        var rest = remaining
        for (index, line) in last.lines.enumerated() { rest[index].remaining = line.remainingAfterPayment }
        let tail = simulate(budget: budget, remaining: rest, date: dates[horizon], initial: false, overrides: [:])
        if tail.conflict == nil {
            return Schedule(payments: prefix.payments + tail.payments)
        }
        // This prefix may not extend to a solution. Only the full search can rule out alternatives.
        let full = FundingSearch(monthCount: dates.count, goals: funding, budget: capacity, deadline: deadline)
        guard let complete = full.solve() else { return nil }
        return payments(from: complete, remaining: remaining, funding: funding, dates: dates)
    }

    private func payments(
        from solution: [FundingRange], remaining: [GoalState], funding: [FundingGoal], dates: [Date]
    ) -> Schedule {
        var schedule = Schedule()
        var balances = remaining.map(\.remaining)
        for month in 0..<(solution.count / funding.count) {
            if Task.isCancelled { return cancelledSchedule(at: dates[month], remaining: remaining) }
            if month > 0 && !balances.contains(where: { $0 > 0 }) { break }
            let lines = remaining.indices.map { index in
                let input = remaining[index]
                let credit = month == 0 ? funding[index].credit / input.scale : 0
                let total = solution[month * funding.count + index].lower / input.scale
                let periods = funding[index].periods(at: month)
                let minimum = input.goal.isProtected ? Self.minimum(
                    remaining: balances[index], credit: credit, periods: periods, minorUnits: input.minorUnits
                ) : nil
                balances[index] -= total - credit
                return Line(id: input.goal.id, total: total, minimum: minimum, credit: credit,
                            cost: cost(total, at: input.goal.rate), remainingAfterPayment: balances[index])
            }
            schedule.payments.append(Payment(date: dates[month], lines: lines))
        }
        return schedule
    }

    private struct FundingGoal {
        let months: Range<Int>
        let target: Decimal
        let credit: Decimal
        let fixedFirst: Decimal?
        let isProtected: Bool
        let rate: Decimal

        func periods(at month: Int) -> Int {
            months.contains(month) ? months.upperBound - month : 0
        }

        func cost(_ amount: Decimal) -> Decimal {
            ProtectedMonthlyBudget.round(amount * rate, .up)
        }

        func lowerCostsByPrefix(monthCount: Int) -> [Decimal] {
            guard isProtected, !months.isEmpty else {
                let fullCost = cost(target)
                return (0..<monthCount).map { $0 + 1 >= months.upperBound ? fullCost : 0 }
            }
            var paid = months.lowerBound > 0 ? credit : 0
            var spent = cost(paid)
            var aboveMinimum: Decimal?
            // Either all payments were the exact minimum (round each conversion), or a
            // first extra minor unit was paid on one of the dates. The cumulative minimum
            // is monotone in prior payments, so one lower bound covers all such deviations.
            return (0..<monthCount).map { month in
                guard months.contains(month) else { return month < months.lowerBound ? spent : cost(target) }
                let periodsLeft = Decimal(periods(at: month))
                func due(_ balance: Decimal) -> Decimal {
                    ProtectedMonthlyBudget.round(balance / periodsLeft, .up)
                }
                let minimum = max(month == 0 ? credit : 0, due(target - paid))
                let amount = month == 0 ? fixedFirst ?? minimum : minimum
                paid += amount
                spent += cost(amount)
                if let prior = aboveMinimum {
                    aboveMinimum = prior + due(target - prior)
                }
                if paid < target, month != 0 || fixedFirst == nil {
                    aboveMinimum = min(aboveMinimum ?? target, paid + 1)
                }
                return aboveMinimum.map { min(spent, cost($0)) } ?? spent
            }
        }
    }

    private struct FundingRange: Equatable {
        var lower: Decimal
        var upper: Decimal
    }

    /// A ceiling conversion makes this an integer allocation problem. Greedy is
    /// cheap and preferred when it works. On failure, search the admissible
    /// minor-unit ranges in month and deadline order so surplus still goes to
    /// the earliest goal whenever there is a complete feasible schedule.
    private struct FundingSearch {
        let monthCount: Int
        let goals: [FundingGoal]
        let budget: Decimal
        let deadline: ContinuousClock.Instant

        private var canContinue: Bool { !Task.isCancelled && ContinuousClock.now < deadline }

        func solve() -> [FundingRange]? {
            guard fitsDeadlinePrefixes() else { return nil }
            let initial = (0..<monthCount).flatMap { month in
                goals.map { goal in
                    let lower = month == 0 ? goal.credit : 0
                    if month == 0, let fixed = goal.fixedFirst {
                        return FundingRange(lower: fixed, upper: fixed)
                    }
                    let upper = goal.months.contains(month) ? goal.target : lower
                    return FundingRange(lower: lower, upper: upper)
                }
            }
            // A window with only some goals available cannot borrow funding
            // from dates when their rows are ineligible.
            var starts = Set(goals.map { $0.months.lowerBound })
            if goals.contains(where: { $0.fixedFirst != nil }) { starts.insert(1) }
            let ends = Set(goals.map { min(monthCount, $0.months.upperBound) }).sorted()
            let windows = starts.sorted().flatMap { start in ends.filter { $0 > start }.map { start..<$0 } }
            var alternatives = [initial]
            while var ranges = alternatives.popLast() {
                guard canContinue else { return nil }
                guard propagate(&ranges), fitsFundingWindows(windows, ranges: ranges) else { continue }
                guard let index = ranges.firstIndex(where: { $0.lower < $0.upper }) else {
                    if constrainMonths(&ranges), constrainGoals(&ranges) { return ranges }
                    continue
                }
                let lower = ranges[index].lower
                let middle = lower + ProtectedMonthlyBudget.round((ranges[index].upper - lower) / 2, .down)
                var lowerHalf = ranges
                lowerHalf[index].upper = middle
                alternatives.append(lowerHalf)
                ranges[index].lower = middle + 1
                alternatives.append(ranges)
            }
            return nil
        }

        private func fitsDeadlinePrefixes() -> Bool {
            var required = Array(repeating: Decimal.zero, count: monthCount)
            for goal in goals {
                guard canContinue else { return false }
                let lowerCosts = goal.lowerCostsByPrefix(monthCount: monthCount)
                for month in required.indices {
                    required[month] += lowerCosts[month]
                    if required[month] > budget * Decimal(month + 1) { return false }
                }
            }
            return true
        }

        private func propagate(_ ranges: inout [FundingRange]) -> Bool {
            // Tight budgets can narrow bounds by a cent per pass. Move on to
            // exhaustive interval branching before the propagation stalls.
            for _ in 0..<32 {
                guard canContinue else { return false }
                let previous = ranges
                guard constrainMonths(&ranges), constrainGoals(&ranges) else { return false }
                if ranges == previous { break }
            }
            return true
        }

        private func constrainMonths(_ ranges: inout [FundingRange]) -> Bool {
            for month in 0..<monthCount {
                guard canContinue else { return false }
                let first = month * goals.count
                let committed = goals.indices.reduce(Decimal.zero) { total, index in
                    total + goals[index].cost(ranges[first + index].lower)
                }
                guard committed <= budget else { return false }
                let available = budget - committed
                for index in goals.indices where ranges[first + index].lower < ranges[first + index].upper {
                    let goal = goals[index]
                    let line = first + index
                    let limit = goal.cost(ranges[line].lower) + available
                    let estimate = ProtectedMonthlyBudget.round(limit / goal.rate, .down)
                    var cap = min(ranges[line].upper, estimate)
                    // Verify the division's boundary using the same rounded cost
                    // predicate, since Decimal division can round at an integer.
                    if cap < ranges[line].upper && goal.cost(cap + 1) <= limit { cap += 1 }
                    if goal.cost(cap) > limit { cap -= 1 }
                    guard cap >= ranges[line].lower else { return false }
                    ranges[line].upper = cap
                }
            }
            return true
        }

        private func constrainGoals(_ ranges: inout [FundingRange]) -> Bool {
            var prefixCosts = Array(repeating: Decimal.zero, count: monthCount)
            for (index, goal) in goals.enumerated() {
                guard canContinue else { return false }
                let lines = stride(from: index, to: ranges.count, by: goals.count)
                let lowerSum = lines.reduce(Decimal.zero) { $0 + ranges[$1].lower }
                // Goals due beyond the prefix may leave any unpaid balance for the suffix.
                let deferred = goal.months.upperBound > monthCount ? goal.target : 0
                let upperSum = lines.reduce(deferred) { $0 + ranges[$1].upper }
                guard lowerSum <= goal.target, upperSum >= goal.target else { return false }

                var prefixUpper = Decimal.zero
                var prefixLower = Decimal.zero
                var fixedPaid = Decimal.zero
                var fixedCost = Decimal.zero
                var suffixUpper = upperSum
                for (month, line) in lines.enumerated() {
                    let old = ranges[line]
                    let periods = goal.periods(at: month)
                    let lower = max(old.lower, goal.target - (upperSum - old.upper))
                    let upper = min(old.upper, goal.target - (lowerSum - old.lower))
                    // Prior payments plus this month's payment times its
                    // remaining dates must cover a protected goal's full target.
                    let protectedLower = goal.isProtected && periods > 0
                        ? ProtectedMonthlyBudget.round(max(0, goal.target - prefixUpper) / Decimal(periods), .up) : 0
                    ranges[line] = FundingRange(lower: max(lower, protectedLower), upper: upper)
                    guard ranges[line].lower <= upper else { return false }
                    prefixUpper += upper
                    suffixUpper -= old.upper
                    let protectedPrefix = goal.isProtected && periods > 0
                        ? ProtectedMonthlyBudget.round(max(0, goal.target - prefixLower) / Decimal(periods), .up) : 0
                    prefixLower += max(ranges[line].lower, protectedPrefix)
                    prefixLower = max(prefixLower, goal.target - suffixUpper)
                    // Once a split is fixed its conversion rounding cannot be recovered
                    // by another payment, even if both amounts are in the same currency.
                    if ranges[line].lower == upper {
                        fixedPaid += upper
                        fixedCost += goal.cost(upper)
                    }
                    prefixCosts[month] += fixedCost + goal.cost(prefixLower - fixedPaid)
                    guard prefixCosts[month] <= budget * Decimal(month + 1) else { return false }
                }
            }
            return true
        }

        private func fitsFundingWindows(_ windows: [Range<Int>], ranges: [FundingRange]) -> Bool {
            guard !windows.isEmpty else { return true }
            let goalPrefixes = goals.indices.map { index in
                stride(from: index, to: ranges.count, by: goals.count).reduce(into: [FundingRange(lower: 0, upper: 0)]) {
                    let prefix = $0[$0.count - 1]
                    $0.append(FundingRange(lower: prefix.lower + ranges[$1].lower,
                                           upper: prefix.upper + ranges[$1].upper))
                }
            }
            for window in windows {
                guard canContinue else { return false }
                let capacity = Decimal(window.count) * budget
                var required = Decimal.zero
                var availableBefore = Decimal(window.lowerBound) * budget
                var availableInside = capacity
                var protectedTarget = Decimal.zero
                var longest = 0
                for (index, goal) in goals.enumerated() {
                    let prefix = goalPrefixes[index]
                    let before = prefix[window.lowerBound]
                    let through = prefix[window.upperBound]
                    let afterUpper = goal.months.upperBound > monthCount
                        ? goal.target : prefix[monthCount].upper - through.upper
                    let inside = max(through.lower - before.lower, goal.target - before.upper - afterUpper)
                    let cost = goal.cost(inside)
                    required += cost
                    if required > capacity { return false }

                    // A future start can force prepayment of several protected goals.
                    // Their individual upper bounds cannot all use the same earlier cash.
                    if goal.isProtected, before.lower < before.upper,
                       goal.months.contains(window.lowerBound), goal.months.upperBound > window.upperBound {
                        protectedTarget += ProtectedMonthlyBudget.round(goal.target * goal.rate, .down)
                        longest = max(longest, goal.periods(at: window.lowerBound))
                    } else {
                        availableBefore -= goal.cost(before.lower)
                        availableInside -= cost
                    }
                }
                // Over k dates, a protected balance with n dates left must pay at
                // least k/n of that balance. Use the longest n as a safe lower bound.
                if longest > 0, (protectedTarget - availableBefore) * Decimal(window.count)
                    > availableInside * Decimal(longest) { return false }
            }
            return true
        }
    }

    private func cost(_ total: Decimal, at rate: Decimal) -> Decimal {
        Self.round(total * rate, .up, minorUnits: budgetMinorUnits)
    }

    private func roundedDown(_ value: Decimal, scale: Decimal) -> Decimal {
        Self.round(value * scale, .down) / scale
    }

    private static func round(_ value: Decimal, _ mode: Decimal.RoundingMode, minorUnits: Int = 0) -> Decimal {
        var value = value
        var integral = Decimal.zero
        NSDecimalRound(&integral, &value, minorUnits, mode)
        return integral
    }
}
