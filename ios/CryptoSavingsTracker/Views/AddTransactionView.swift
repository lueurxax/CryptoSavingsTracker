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
    @Environment(\.colorScheme) private var colorScheme
    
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
    @FocusState private var amountFieldFocused: Bool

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
                transactionForm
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
        ) { error in
            if error.isRetryable {
                Button("Retry") {
                    Task { await saveTransaction() }
                }
            }
            Button(error.isRetryable ? "Cancel" : "OK", role: .cancel) {}
        } message: { error in
            Text([
                error.message,
                error.recoverySuggestion
            ].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

    private var transactionForm: some View {
#if os(macOS)
        VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
            Text("New Transaction")
                .font(.title2.weight(.semibold))
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            transactionFields

            HStack(spacing: 12) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                saveButton
                    .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .defaultFocus($amountFieldFocused, true)
        .padding(24)
        .frame(width: 440)
        .background(DesignSystemColors.canvas(colorScheme))
        .tint(DesignSystemColors.link(colorScheme))
#else
        NavigationStack {
            ScrollView {
                transactionFields
                    .padding(DesignSystemLayout.contentInset)
            }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                saveButton
                    .buttonStyle(DesignSystemPrimaryButtonStyle())
                    .padding(.horizontal, DesignSystemLayout.contentInset)
                    .padding(.vertical, 12)
                    .background(DesignSystemColors.canvas(colorScheme))
            }
            .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
            .navigationTitle("New Transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .tint(DesignSystemColors.link(colorScheme))
#endif
    }

    private var transactionFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Asset")
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                Spacer()
                Text(asset.currency)
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
#if os(macOS)
                    .accessibilityLabel("Asset currency \(asset.currency)")
#endif
                    .accessibilityIdentifier("transactionAssetCurrencyLabel")
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Deposit Amount")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .accessibilityHidden(true)
                TextField("Deposit Amount", text: $amount, prompt: Text("0"))
                    .designSystemAmount(.title2.weight(.semibold))
                    .designSystemDecimalKeyboard()
                    .focused($amountFieldFocused)
                    .platformTouchTarget()
                    .accessibilityLabel("Deposit amount in \(asset.currency)")
                    .accessibilityIdentifier("transactionAmountField")
            }

            goalDepositSuggestionButton

            Divider()

            VStack(alignment: .leading, spacing: 4) {
#if os(macOS)
                Text("Comment (optional)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .accessibilityHidden(true)
#endif
                TextField("Comment (optional)", text: $comment)
                    .platformTouchTarget()
                    .accessibilityIdentifier("transactionCommentField")
            }

            DatePicker("Date", selection: $transactionDate, displayedComponents: [.date])
#if os(macOS)
                .datePickerStyle(.field)
#endif
                .accessibilityIdentifier("transactionDatePicker")
        }
        .designSystemCard(.groupedFields)
    }

    private var saveButton: some View {
        Button("Save") {
            Task { await saveTransaction() }
        }
        .disabled(!isValidInput)
        .accessibilityIdentifier("saveTransactionButton")
    }

    @ViewBuilder
    private var goalDepositSuggestionButton: some View {
        if let suggestion = goalDepositSuggestion {
            Button {
                amount = suggestion.amountText
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Remaining for \(suggestion.goalName)")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Label("\(suggestion.amountText) \(asset.currency)", systemImage: "arrow.turn.up.left")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(DesignSystemColors.link(colorScheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
                .platformTouchTarget()
                .contentShape(Rectangle())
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
        let result = await AddTransactionSaveCoordinator.save(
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
    ) async -> SaveResult {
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
            try await PersistenceOperationTransaction.withMutationAdmission {
                _ = try service.createTransaction(
                    for: asset,
                    amount: depositAmount,
                    date: date,
                    comment: comment.isEmpty ? nil : comment,
                    autoAllocateGoalId: autoAllocateGoalId
                )
            }
            return SaveResult(shouldDismiss: true, error: nil)
        } catch {
            #if REVOLUT_SANDBOX
            switch error {
            case RevolutBoundary.Error.unsupported, RevolutClientError.code("unsupported_in_pilot"):
                if asset.revolutEnrollmentCurrency != nil ||
                    RevolutSandboxClient.shared.disclosureEnrollment?.assetIDs.contains(asset.id) == true {
                    return SaveResult(shouldDismiss: false, error: UserFacingError(
                        title: "Transaction Not Saved",
                        message: "The linked Revolut account supplies this asset’s balance, so manual deposits are unavailable."
                    ))
                }
            default:
                break
            }
            #endif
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
