import SwiftData
import SwiftUI

struct CashFlowSalaryForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Query(sort: \Goal.name) private var goals: [Goal]

    let assetID: UUID?
    let transactionID: UUID?

    @State private var movements: [Transaction] = []
    @State private var movement: Transaction?
    @State private var origin: Transaction?
    @State private var month = Date()
    @State private var amounts: [UUID: String] = [:]
    @State private var reserve = ""
    @State private var preview: CashSalaryPreview?
    @State private var error: String?
    @State private var dirty = false
    @State private var busy = false
    @State private var editing = false
    @State private var initialized = false

    var body: some View {
        CashFlowForm(title: "Allocate salary", dirty: dirty, busy: busy) {
            if let movement, let currencyCode {
                CashFlowHero(
                    title: "Salary deposit",
                    amount: CashFlowText.format(CashFlowMath.decimal(movement.amount), currencyCode: currencyCode, locale: locale),
                    icon: .crypto,
                    detail: movement.date.formatted(date: .abbreviated, time: .omitted)
                )
            }
            depositDetails
            if let preview, let currencyCode {
                allocationFields(preview, currencyCode: currencyCode)
            } else if movement != nil && error == nil {
                ProgressView("Checking the deposit…")
                    .frame(maxWidth: .infinity)
            }
            if let error {
                CashFlowNotice(message: error, symbol: "exclamationmark.circle", warning: true)
            }
        } footer: {
            if preview?.existing != nil && !editing {
                Button("Edit entry") { editing = true }
                    .buttonStyle(DesignSystemPrimaryButtonStyle())
                    .accessibilityIdentifier("cashFlowEditSalary")
            } else {
                Button(busy ? "Saving…" : "Allocate salary") { Task { await save() } }
                    .buttonStyle(DesignSystemPrimaryButtonStyle())
                    .disabled(busy || preview == nil || hasInvalidAmounts || (total <= 0 && preview?.existing == nil)
                              || total > (preview?.maximum ?? 0))
                    .accessibilityIdentifier("cashFlowAllocateSalary")
            }
        }
        .task { loadMovements() }
        .task(id: loadID) { await loadPreview() }
    }

    private var currencyCode: String? { movement?.asset?.currency.uppercased() }

    private var activeGoals: [Goal] { goals.filter { $0.lifecycleStatus == .active } }
    private var monthLabel: String { MonthlyExecutionRecord.monthLabel(from: month) }
    private var loadID: String {
        [movement?.id.uuidString ?? "", origin?.id.uuidString ?? "", monthLabel].joined(separator: "|")
    }

    private var deposits: [Transaction] {
        guard let assetID else { return movements }
        return movements.filter { $0.asset?.id == assetID }
    }

    private var priorDeposits: [Transaction] {
        guard let movement, let currencyCode else { return [] }
        return movements.filter {
            $0.asset?.id != movement.asset?.id && $0.asset?.currency.uppercased() == currencyCode && $0.date <= movement.date
        }
    }

    private var visibleGoals: [Goal] {
        activeGoals + goals.filter { $0.lifecycleStatus != .active && amounts[$0.id] != nil }
    }

    private func parse(_ input: String) -> Decimal? {
        guard let currencyCode else { return nil }
        return MoneyInputParser.parse(rawText: input, currency: currencyCode, locale: locale).amount?.value
    }

    private var parsedAllocations: [UUID: Decimal] { amounts.compactMapValues(parse) }
    private var parsedReserve: Decimal { parse(reserve) ?? 0 }
    private var total: Decimal { parsedAllocations.values.reduce(parsedReserve, +) }
    private var hasInvalidAmounts: Bool {
        amounts.values.contains { !$0.isEmpty && parse($0) == nil } || (!reserve.isEmpty && parse(reserve) == nil)
    }

    private var depositDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                CashFlowPicker(
                    title: "Salary deposit", items: deposits, selectedID: movement?.id,
                    label: CashFlowText.movement, detail: { $0.asset.map(CashFlowText.asset) }
                ) { selection in
                    movement = selection
                    origin = nil
                    month = selection.date
                    preview = nil
                    editing = false
                    dirty = false
                }
            } label: {
                CashFlowPickerRow(
                    label: "Salary source",
                    selection: movement?.asset.map(CashFlowText.asset) ?? "Select a deposit from Transaction History"
                )
            }
            .disabled(busy || (dirty && editing))
            Divider()
            DatePicker("Contribution month", selection: $month, displayedComponents: .date)
                .onChange(of: monthLabel) { _, _ in preview = nil }
                .disabled(busy || (preview?.existing != nil && !editing))
                .accessibilityHint("Choose a date in the month you want to fund.")
            if !priorDeposits.isEmpty && preview?.existing == nil {
                Divider()
                NavigationLink {
                    CashFlowPicker(
                        title: "Original salary deposit", items: priorDeposits, selectedID: origin?.id,
                        label: CashFlowText.movement, detail: { $0.asset.map(CashFlowText.asset) }
                    ) { selection in
                        origin = selection
                        preview = nil
                    }
                } label: {
                    CashFlowPickerRow(
                        label: "Received on another address?",
                        selection: origin.map(CashFlowText.movement) ?? "Link the original salary deposit"
                    )
                }
                .disabled(busy)
                if origin != nil {
                    Button("Clear original deposit") { origin = nil; preview = nil }
                }
            }
        }
        .designSystemCard(.groupedFields)
    }

    private func allocationFields(_ preview: CashSalaryPreview, currencyCode: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaptiveSummaryRow(
                label: "Available from this deposit",
                value: CashFlowText.format(preview.maximum, currencyCode: currencyCode, locale: locale)
            )
            if preview.alreadyAllocated > 0 {
                AdaptiveSummaryRow(
                    label: "Already allocated",
                    value: CashFlowText.format(preview.alreadyAllocated, currencyCode: currencyCode, locale: locale)
                )
            }
            Divider()
            ForEach(visibleGoals, id: \.id) { goal in
                CashFlowAmountField(title: goal.name, currencyCode: currencyCode, icon: .crypto, input: allocationInput(goal.id))
                    .disabled(goal.lifecycleStatus != .active)
            }
            CashFlowAmountField(
                title: "Spending reserve", currencyCode: currencyCode, icon: .crypto,
                input: Binding(get: { reserve }, set: { reserve = $0; dirty = true }),
                optional: true
            )
            if total > preview.maximum {
                CashFlowNotice(
                    message: "Allocations exceed this deposit by \(CashFlowText.format(total - preview.maximum, currencyCode: currencyCode, locale: locale)).",
                    symbol: "exclamationmark.circle",
                    warning: true
                )
            } else if total < preview.maximum {
                AdaptiveSummaryRow(
                    label: "Unallocated",
                    value: CashFlowText.format(preview.maximum - total, currencyCode: currencyCode, locale: locale)
                )
            }
        }
        .disabled(busy || (preview.existing != nil && !editing))
        .designSystemCard(.groupedFields)
    }

    private func allocationInput(_ goal: UUID) -> Binding<String> {
        Binding(
            get: { amounts[goal, default: ""] },
            set: { amounts[goal] = $0; dirty = true }
        )
    }

    private func loadMovements() {
        guard !initialized else { return }
        initialized = true
        do {
            movements = try CashFlowService(context: context).movements(positive: true)
            if let transactionID, let selected = deposits.first(where: { $0.id == transactionID }) {
                movement = selected
                month = selected.date
            } else if transactionID != nil {
                error = "This deposit is unavailable. Choose another from Transaction History."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadPreview() async {
        guard let movement, let currencyCode else { return }
        do {
            error = nil
            let value = try await CashFlowService(context: context).salaryPreview(
                movement: movement, origin: origin, month: monthLabel
            )
            try Task.checkCancellation()
            amounts = value.allocations.mapValues { CashFlowText.input($0, currencyCode: currencyCode, locale: locale) }
            reserve = value.reserve > 0 ? CashFlowText.input(value.reserve, currencyCode: currencyCode, locale: locale) : ""
            preview = value
            dirty = false
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard let movement, let preview else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await CashFlowService(context: context).allocateSalary(
                movement: movement, origin: origin, allocations: parsedAllocations,
                reserve: parsedReserve, month: monthLabel, existing: preview.existing
            )
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
