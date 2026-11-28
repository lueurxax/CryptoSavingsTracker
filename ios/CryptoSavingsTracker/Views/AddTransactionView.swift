//
//  AddTransactionView.swift
//  CryptoSavingsTracker
//
//  Created by user on 26/07/2025.
//

import SwiftUI
import SwiftData

struct AddTransactionView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    
    let asset: Asset
    let autoAllocateGoalId: UUID?
    private let suggestedGoalID: UUID?
    private let transactionServiceFactory: @MainActor (ModelContext) -> TransactionMutationServiceProtocol
    
    @State private var amount = ""
    @State private var comment = ""
    @State private var transactionDate = Date()
    @State private var goalDepositSuggestion: TransactionGoalDepositSuggestion?
    @State private var accessErrorMessage: String?
    @State private var saveError: UserFacingError?
#if os(iOS) || os(macOS)
    @FocusState private var amountFieldFocused: Bool
#endif

    init(
        asset: Asset,
        prefillAmount: Double? = nil,
        autoAllocateGoalId: UUID? = nil,
        suggestedGoalID: UUID? = nil,
        transactionServiceFactory: @escaping @MainActor (ModelContext) -> TransactionMutationServiceProtocol = {
            DIContainer.shared.makeTransactionMutationService(modelContext: $0)
        }
    ) {
        self.asset = asset
        self.autoAllocateGoalId = autoAllocateGoalId
        self.suggestedGoalID = suggestedGoalID
        self.transactionServiceFactory = transactionServiceFactory
        if let prefillAmount {
            _amount = State(initialValue: Self.formatAmount(prefillAmount))
        }
    }
    
    var body: some View {
        Group {
            if let accessErrorMessage {
                NavigationStack {
                    ContentUnavailableView(
                        "Read-Only Shared Goal",
                        systemImage: "hand.raised.fill",
                        description: Text(accessErrorMessage)
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") {
                                dismiss()
                            }
                        }
                    }
                }
            } else {
#if os(macOS)
                macOSTransactionForm
#else
                NavigationStack {
                    Form {
                        Section {
                            HStack {
                                Text("Asset:")
                                Spacer()
                                Text(asset.currency)
                                    .foregroundStyle(AccessibleColors.secondaryText)
                                    .accessibilityIdentifier("transactionAssetCurrencyLabel")
                            }
                            .padding(.vertical, 4)

                            TextField("Deposit Amount", text: $amount)
                                .accessibilityIdentifier("transactionAmountField")
                                .keyboardType(.decimalPad)
                                .focused($amountFieldFocused)
                                .padding(.vertical, 4)

                            goalDepositSuggestionButton

                            TextField("Comment (optional)", text: $comment)
                                .accessibilityIdentifier("transactionCommentField")
                                .padding(.vertical, 4)

                            DatePicker(
                                "Date",
                                selection: $transactionDate,
                                displayedComponents: [.date]
                            )
                            .accessibilityIdentifier("transactionDatePicker")
                            .padding(.vertical, 4)
                        } header: {
                            Text("Transaction Details")
                        } footer: {
                            Text("Enter the amount you're depositing and optionally add a comment for reference.")
                        }
                        .padding(.horizontal, 4)
                    }
                    .padding(.top, 8)
                    .navigationTitle("New Transaction")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("Cancel") {
                                dismiss()
                            }
                        }

                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("Save") {
                                Task { await saveTransaction() }
                            }
                            .disabled(!isValidInput)
                            .accessibilityIdentifier("saveTransactionButton")
                        }
                    }
                }
#endif
            }
        }
        .onAppear {
            validateWritableContext()
#if os(iOS)
            amountFieldFocused = true
#endif
        }
        .task(id: asset.id) {
            guard accessErrorMessage == nil else { return }
            await loadGoalDepositSuggestion()
        }
        .alert(
            "Transaction Not Saved",
            isPresented: Binding(
                get: { saveError != nil },
                set: { isPresented in
                    if !isPresented {
                        saveError = nil
                    }
                }
            ),
            presenting: saveError
        ) { _ in
            Button("Retry") {
                Task { await saveTransaction() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { error in
            Text([
                error.message,
                error.recoverySuggestion
            ].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

#if os(macOS)
    private var macOSTransactionForm: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text("New Transaction")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 16)

                Text(asset.currency)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AccessibleColors.primaryText)
                    .accessibilityLabel("Asset currency \(asset.currency)")
                    .accessibilityIdentifier("transactionAssetCurrencyLabel")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Deposit Amount")
                    .font(.subheadline.weight(.medium))
                    .accessibilityHidden(true)

                TextField("Deposit Amount", text: $amount, prompt: Text("0"))
                    .accessibilityLabel("Deposit amount in \(asset.currency)")
                    .accessibilityIdentifier("transactionAmountField")
                    .focused($amountFieldFocused)

                goalDepositSuggestionButton
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Comment (optional)")
                        .font(.subheadline.weight(.medium))
                        .accessibilityHidden(true)

                    TextField("Comment (optional)", text: $comment, prompt: Text(""))
                        .accessibilityIdentifier("transactionCommentField")
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Date")
                        .font(.subheadline.weight(.medium))
                        .accessibilityHidden(true)

                    DatePicker("Date", selection: $transactionDate, displayedComponents: [.date])
                        .datePickerStyle(.field)
                        .labelsHidden()
                        .accessibilityLabel("Date")
                        .accessibilityIdentifier("transactionDatePicker")
                }
            }

            VStack(spacing: 12) {
                Divider()

                HStack(spacing: 8) {
                    Spacer()

                    Button("Cancel", role: .cancel) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("Save") {
                        Task { await saveTransaction() }
                    }
                    .disabled(!isValidInput)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveTransactionButton")
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .defaultFocus($amountFieldFocused, true)
        .padding(24)
        .frame(width: 440)
    }
#endif

    @ViewBuilder
    private var goalDepositSuggestionButton: some View {
        if let suggestion = goalDepositSuggestion {
            Button {
                amount = suggestion.amountText
            } label: {
#if os(macOS)
                HStack(spacing: 12) {
                    Text("Remaining for \(suggestion.goalName)")
                        .font(.subheadline)
                        .foregroundStyle(AccessibleColors.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)

                    Label("\(suggestion.amountText) \(asset.currency)", systemImage: "arrow.turn.up.left")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .layoutPriority(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
#else
                VStack(alignment: .leading, spacing: 3) {
                    Text("Remaining for \(suggestion.goalName)")
                        .font(.caption)
                        .foregroundStyle(AccessibleColors.secondaryText)
                    Label("\(suggestion.amountText) \(asset.currency)", systemImage: "arrow.turn.up.left")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
#endif
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("transactionGoalDepositSuggestion")
            .accessibilityHint("Fills in the deposit amount.")
        }
    }

    private func loadGoalDepositSuggestion() async {
        goalDepositSuggestion = nil
        let dependencies = DIContainer.shared
        let suggestion = await TransactionGoalDepositSuggestion.calculate(
            for: asset,
            autoAllocateGoalID: autoAllocateGoalId,
            suggestedGoalID: suggestedGoalID,
            tatumService: dependencies.tatumService,
            exchangeRateService: dependencies.exchangeRateService,
            locale: .current
        )
        if !Task.isCancelled {
            goalDepositSuggestion = suggestion
        }
    }
    
    private var isValidInput: Bool {
        AddTransactionSaveCoordinator.parsedAmount(
            amount,
            currency: asset.currency,
            locale: .current
        ).map { $0 > 0 } ?? false
    }
    
    private func saveTransaction() async {
        let result = AddTransactionSaveCoordinator.save(
            asset: asset,
            amountText: amount,
            date: transactionDate,
            comment: comment,
            autoAllocateGoalId: autoAllocateGoalId,
            service: transactionServiceFactory(modelContext)
        )

        if let error = result.error {
            saveError = error
            return
        }

        if result.shouldDismiss {
            saveError = nil
            dismiss()
        }
    }

    private func validateWritableContext() {
        do {
            try DIContainer.shared.familyShareAccessGuard.assertOwnerWritable(asset: asset)
        } catch {
            accessErrorMessage = error.localizedDescription
        }
    }

    private static func formatAmount(_ amount: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 8
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount)) ?? "\(amount)"
    }
}

@MainActor
enum AddTransactionSaveCoordinator {
    struct SaveResult: Equatable {
        let shouldDismiss: Bool
        let error: UserFacingError?
    }

    static func save(
        asset: Asset,
        amountText: String,
        locale: Locale = .current,
        date: Date,
        comment: String,
        autoAllocateGoalId: UUID?,
        service: TransactionMutationServiceProtocol
    ) -> SaveResult {
        guard let depositAmount = parsedAmount(
            amountText,
            currency: asset.currency,
            locale: locale
        ), depositAmount > 0 else {
            return SaveResult(shouldDismiss: false, error: nil)
        }

        #if DEBUG
        if UITestFlags.consumeSimulatedTransactionSaveFailureIfNeeded() {
            return SaveResult(
                shouldDismiss: false,
                error: UserFacingError(
                    title: "Transaction Not Saved",
                    message: "Your transaction could not be saved.",
                    recoverySuggestion: "Check that the goal is still writable, then retry.",
                    isRetryable: true,
                    category: .dataCorruption
                )
            )
        }
        #endif

        do {
            _ = try service.createTransaction(
                for: asset,
                amount: depositAmount,
                date: date,
                comment: comment.isEmpty ? nil : comment,
                autoAllocateGoalId: autoAllocateGoalId
            )
            return SaveResult(shouldDismiss: true, error: nil)
        } catch {
            return SaveResult(
                shouldDismiss: false,
                error: PersistenceMutationErrorPresentation.userFacingError(
                    for: error,
                    title: "Transaction Not Saved",
                    fallbackMessage: "Your transaction could not be saved.",
                    fallbackRecoverySuggestion: "Check that the goal is still writable, then retry."
                )
            )
        }
    }

    static func parsedAmount(
        _ amountText: String,
        currency: String,
        locale: Locale
    ) -> Double? {
        MoneyInputParser.parse(
            rawText: amountText,
            currency: currency,
            locale: locale
        ).amount?.doubleValue
    }
}
