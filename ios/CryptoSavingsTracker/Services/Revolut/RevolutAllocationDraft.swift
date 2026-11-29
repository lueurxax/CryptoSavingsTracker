#if REVOLUT_SANDBOX
import Foundation

/// The native-currency draft in the existing Manage Allocations screen is anchored to the
/// revision the owner actually edited, even if another window subsequently loads a newer split.
struct RevolutAllocationDraft {
    var baseline: RevolutWireAsset?
    var text: [String: String] = [:]
    var allocateAllGoal: UUID?
    var changed = false

    mutating func load(_ state: RevolutWireAsset) {
        baseline = state
        text = state.assignments.mapValues(\.entry)
        allocateAllGoal = nil; changed = false
    }

    mutating func addFree(to goal: UUID, from state: RevolutWireAsset) throws {
        guard let free = state.projection?.free.units, free > 0, !changed,
              state.splitRevision == baseline?.splitRevision else { throw RevolutClientError.outdated }
        let existing = state.assignments[goal.revolutKey]?.units ?? 0
        let (total, overflow) = existing.addingReportingOverflow(free)
        guard !overflow else { throw RevolutClientError.invalidAmount }
        text[goal.revolutKey] = RevolutWireMoney(total, state.currency).entry
        allocateAllGoal = goal; changed = true
    }

    func amounts(_ currency: String, locale: Locale) throws -> [String: RevolutWireMoney] {
        var values: [String: RevolutWireMoney] = [:]
        for (id, input) in text {
            let amount = try RevolutWireMoney.fromEntry(input, currency: currency, locale: locale)
            if amount.units != 0 || baseline?.assignments[id] != nil { values[id] = amount }
        }
        return values
    }
}

#endif
