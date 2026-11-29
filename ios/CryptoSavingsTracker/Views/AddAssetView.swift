    //
    //  AddAssetView.swift
    //  CryptoSavingsTracker
    //
    //  Created by user on 26/07/2025.
    //

import SwiftUI
import SwiftData
import Foundation

private enum AssetKind: String, CaseIterable, Identifiable {
    case crypto = "Crypto"
    case fiat = "Fiat"

    var id: String { rawValue }
}

struct AddAssetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @StateObject private var currencyViewModel = CurrencyViewModel()
    private let tatumService = TatumService(client: TatumClient.shared, chainService: ChainService.shared)
    
    let goal: Goal
    @State private var bankDraft: AssetBalanceSourceDraft
    
    @State private var currency = ""
    @State private var address = ""
    @State private var chainId: String? = nil
    @State private var predictedChain: TatumChain?
    @State private var errorMessage: String? = nil
    @State private var showingHelp = false
    @State private var showingCurrencyPicker = false
    @State private var currencySearchText = ""
    @State private var assetKind: AssetKind = .crypto
    
    // Form validation state
    @State private var hasAttemptedSubmit = false
    @State private var currencyFieldTouched = false
    @State private var addressFieldTouched = false
    @State private var accessErrorMessage: String?

    init(goal: Goal, bankDraft: AssetBalanceSourceDraft? = nil) {
        let draft = bankDraft ?? AssetBalanceSourceDraft()
        self.goal = goal
        _bankDraft = State(initialValue: draft)
        if let existingAsset = draft.asset {
            _currency = State(initialValue: existingAsset.currency)
            _assetKind = State(initialValue: existingAsset.isCrypto ? .crypto : .fiat)
        }
    }

    private var existingAsset: Asset? { bankDraft.asset }
    private var revolut: RevolutAssetBalanceFlow { bankDraft.flow }

    private var isUITestFlow: Bool {
        #if DEBUG
        UITestFlags.isEnabled
        #else
        false
        #endif
    }
    
    // Computed validation properties
    private var showCurrencyError: Bool {
        (hasAttemptedSubmit || currencyFieldTouched) && currency.isEmpty
    }
    
    private var showChainError: Bool {
        (hasAttemptedSubmit || addressFieldTouched) && !address.isEmpty && assetKind == .crypto && predictedChain == nil && chainId == nil
    }
    
    private var isFormValid: Bool {
        if assetKind == .fiat {
            return !currency.isEmpty
        }
        return !currency.isEmpty && (address.isEmpty || predictedChain != nil || chainId != nil)
    }

    private var canConnectRevolut: Bool {
        assetKind == .fiat && RevolutAssetLink.supports(currency: bankCurrency, isManuallyTracked: true)
    }

    private var bankCurrency: String {
        AssetPersistenceIdentityPolicy.canonicalProviderCurrency(currency, chainId: nil)
    }

    private var editableCurrency: Binding<String> {
        Binding(get: { currency }, set: { if !protectBankDraft { currency = $0 } })
    }

    private func bankSelectionMatches(_ expected: String) -> Bool {
        guard bankCurrency == expected, canConnectRevolut else { return false }
        if let existingAsset,
           AssetPersistenceIdentityPolicy.canonicalProviderCurrency(existingAsset.currency, chainId: nil) != expected {
            return false
        }
        if let account = bankDraft.selectedAccount, account.currency != expected { return false }
        if let link = revolut.localAssetLink {
            if link.account.currency != expected { return false }
            if let account = bankDraft.selectedAccount, account != link.account { return false }
        }
        if let snapshot = revolut.cloudBalance, snapshot.currency != expected { return false }
        return true
    }

    private var balanceSource: some View {
        @Bindable var draft = bankDraft
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Balance Source", selection: Binding(get: { draft.useRevolut }, set: changeSource)) {
                Text("Manual").tag(false)
                Text("Revolut").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("asset.balanceSource")
            if draft.useRevolut {
                AssetRevolutSourceFields(flow: revolut, currency: bankCurrency, selectedAccount: $draft.selectedAccount,
                                         authenticating: $draft.authenticating)
            } else if existingAsset?.isRevolutBacked == true {
                Text("Saving disconnects Revolut and returns this asset to its manual balance.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var bankOperationInProgress: Bool { revolut.isBusy || bankDraft.authenticating || bankDraft.isSaving }

    private var canSave: Bool {
        guard isFormValid, !bankOperationInProgress else { return false }
        if !bankDraft.useRevolut { return true }
        guard bankSelectionMatches(bankCurrency) else { return false }
        if existingAsset?.isRevolutBacked == true, !revolut.usingThisDevice { return true }
        return bankDraft.selectedAccount != nil || revolut.localAssetLink != nil && revolut.canReadBank
    }

    private var protectBankDraft: Bool {
        bankOperationInProgress || revolut.pending != nil || revolut.consent != nil || bankDraft.claim != nil || revolut.hasDraftKey
    }

    private func changeSource(_ enabled: Bool) {
        guard enabled != bankDraft.useRevolut, !bankOperationInProgress else { return }
        if enabled {
            if let existingAsset, !existingAsset.isRevolutBacked {
                do {
                    try DIContainer.shared.makeAssetMutationService(modelContext: modelContext)
                        .validateRevolutBinding(for: existingAsset)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            }
            errorMessage = nil
            bankDraft.useRevolut = true
        } else {
            Task {
                guard await cancelBankDraft() else { return }
                bankDraft.selectedAccount = nil
                bankDraft.useRevolut = false
            }
        }
    }

    private var saveAccessibilityLabel: Text {
        isFormValid ? Text("Save asset") : Text("Save disabled: \(validationMessage)")
    }
    
    private var filteredCurrencies: [CoinInfo] {
        let candidates = assetKind == .fiat
            ? CurrencySearch.fiatCatalog(from: currencyViewModel.supportedCurrencies)
            : currencyViewModel.coinInfos
        return CurrencySearch.rankedMatches(in: candidates, query: currencySearchText)
    }

    private var trackingStatusGuide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tracking states you'll see after adding a wallet:")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            ForEach(BalanceState.CryptoTrackingStatus.allCases, id: \.self) { status in
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title)
                        .font(.caption)
                        .fontWeight(.semibold)
                    Text(status.addAssetDescription)
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }

            Text("Wallet addresses are optional and stay read-only once saved for tracking. If a refresh fails, the last successful balance stays visible while the status changes to Needs Attention.")
                .font(.caption2)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
    }
}

extension AddAssetView {
    var body: some View {
        Group {
            if let accessErrorMessage {
                ContentUnavailableView(
                    "Read-Only Shared Goal",
                    systemImage: "hand.raised.fill",
                    description: Text(accessErrorMessage)
                )
            } else if let existingAsset {
                editForm(existingAsset)
            } else {
#if os(macOS)
            VStack(spacing: 16) {
                Text("New Asset")
                    .font(.title2)
                    .padding(.top)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // MARK: Error banner
                        if let errorMessage = errorMessage {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(DesignSystemColors.error(colorScheme))
                                Text(errorMessage)
                                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                Spacer()
                                Button("Dismiss") { self.errorMessage = nil }
                                    .font(.caption)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .padding(12)
                            .background(DesignSystemColors.error(colorScheme).opacity(0.09))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }

                        // MARK: Asset type
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Asset Type:")
                            Picker("Asset Type", selection: $assetKind) {
                                ForEach(AssetKind.allCases) { kind in
                                    Text(kind.rawValue).tag(kind)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(protectBankDraft)
                            .frame(maxWidth: 240)
                            if assetKind == .fiat {
                                Text("Fiat assets use the selected currency and do not require a wallet address.")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                        }

                        // MARK: Currency picker
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Currency:")
                                Text("*").foregroundColor(DesignSystemColors.error(colorScheme))
                                Spacer()
                                Button(action: { showingHelp = true }) {
                                    Image(systemName: "questionmark.circle")
                                        .font(.caption)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("Show help about asset tracking types")
                                Button(action: { 
                                    currencyFieldTouched = true
                                    showingCurrencyPicker = true 
                                }) {
                                    HStack {
                                        Text(currency.isEmpty ? "Select Currency" : currency)
                                            .foregroundStyle(currency.isEmpty
                                            ? DesignSystemColors.secondaryText(colorScheme)
                                            : DesignSystemColors.primaryText(colorScheme))
                                        Image(systemName: "chevron.down")
                                            .font(.caption)
                                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    }
                                }
                                .designSystemSecondaryButton()
                                .disabled(protectBankDraft)
                            }
                            if showCurrencyError {
                                Text("Please select a currency")
                                    .font(.caption)
                                    .foregroundColor(DesignSystemColors.error(colorScheme))
                            }
                        }

                        if assetKind == .crypto {
                            // MARK: On-chain tracking
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Address:")
                                HStack {
                                    TextField(
                                        addressPlaceholder,
                                        text: $address
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    .disableAutocorrection(true)
                                    .frame(maxWidth: 300)
                                    .onTapGesture {
                                        addressFieldTouched = true
                                    }
                                    .onChange(of: address) { _, _ in
                                        addressFieldTouched = true
                                    }
                                }

                                if !address.isEmpty {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Chain:")
                                        Picker("Chain", selection: Binding(
                                            get: { predictedChain?.id ?? chainId ?? "" },
                                            set: { newValue in
                                                if newValue.isEmpty {
                                                    chainId = nil
                                                } else {
                                                    chainId = newValue
                                                    predictedChain = nil
                                                }
                                            }
                                        )) {
                                            Text("Select Chain").tag("")
                                            ForEach(tatumService.supportedChains) { chain in
                                                Text("\(chain.name) (\(chain.nativeCurrencySymbol))")
                                                    .tag(chain.id)
                                            }
                                        }
                                        .pickerStyle(.menu)
                                        .frame(minWidth: 200)

                                        if showChainError {
                                            Text("Please select a blockchain network")
                                                .font(.caption)
                                                .foregroundColor(DesignSystemColors.error(colorScheme))
                                        }
                                    }
                                }
                            }

                            trackingStatusGuide
                        }

                        if canConnectRevolut {
                            balanceSource
                        }

                        // MARK: Footer note
                        Text("This asset will be tracked against your goal of \(goal.targetAmount, specifier: "%.2f") \(goal.currency).")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                    .padding(.horizontal, 24)
                }
                .padding(.top, 8)

                Divider()

                // MARK: Action buttons
                HStack {
                    Button("Cancel", action: cancelEditor)
                        .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button {
                        Task { await saveAsset() }
                    } label: {
                        if bankDraft.isSaving {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Text("Save")
                        }
                    }
                    .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                    .disabled(!canSave)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveAssetButton")
                    .accessibilityLabel(saveAccessibilityLabel)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .frame(minWidth: 500, minHeight: 450)

            // NAV-MOD: MOD-01
            .popover(isPresented: $showingCurrencyPicker) {
                VStack(spacing: 0) {
                    // Search field
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        TextField("Search currencies...", text: $currencySearchText)
                            .textFieldStyle(.plain)
                    }
                    .padding(12)
                    
                    Divider()
                    
                    // Currency list
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(filteredCurrencies, id: \.id) { coin in
                                Button(action: {
                                    editableCurrency.wrappedValue = coin.symbol.uppercased()
                                    showingCurrencyPicker = false
                                    currencySearchText = ""
                                }) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(coin.symbol.uppercased())
                                                .font(.system(.body, design: .monospaced))
                                                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                            Text(coin.name)
                                                .font(.caption)
                                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                        }
                                        Spacer()
                                        if coin.symbol.uppercased() == currency {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(DesignSystemColors.link(colorScheme))
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .background(coin.symbol.uppercased() == currency
                                    ? DesignSystemColors.info(colorScheme).opacity(0.12)
                                    : Color.clear)
                                
                                Divider()
                                    .padding(.leading, 12)
                            }
                        }
                    }
                    .frame(maxHeight: 400)
                }
                .frame(width: 350, height: 450)
            }
#else
            NavigationStack {
                Form {
                    // Error Message Section
                    if let errorMessage = errorMessage {
                        Section {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(DesignSystemColors.error(colorScheme))
                                VStack(alignment: .leading) {
                                    Text(errorMessage)
                                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                    Button("Dismiss") {
                                        self.errorMessage = nil
                                    }
                                    .font(.caption)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                            .background(DesignSystemColors.error(colorScheme).opacity(0.09))
                            .cornerRadius(8)
                        }
                        .padding(.horizontal, 4)
                    }
                    
                    Section(header: HStack {
                        Text("Asset Details")
                        Spacer()
                        Button(action: { showingHelp = true }) {
                            Image(systemName: "questionmark.circle")
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Show help about asset tracking types")
                    }) {
                        HStack {
                            Text("Asset Type:")
                                .accessibilityLabel("Asset type selection")
                            Spacer()
                            Picker("Asset Type", selection: $assetKind) {
                                ForEach(AssetKind.allCases) { kind in
                                    Text(kind.rawValue).tag(kind)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 220)
                            .accessibilityIdentifier("assetTypePicker")
                            .disabled(protectBankDraft)
                        }
                        .padding(.vertical, 4)

                        if assetKind == .fiat {
                            Text("Fiat assets use the selected currency and do not require a wallet address.")
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }

                        HStack {
                            Text("Currency:")
                                .accessibilityLabel("Currency selection")
                            Text("*")
                                .foregroundColor(DesignSystemColors.error(colorScheme))
                                .accessibilityHidden(true)
                            Spacer()
                            Button(action: { 
                                currencyFieldTouched = true
                                showingCurrencyPicker = true 
                            }) {
                                HStack {
                                    Text(currency.isEmpty ? "Select Currency" : currency)
                                        .foregroundStyle(currency.isEmpty
                                            ? DesignSystemColors.secondaryText(colorScheme)
                                            : DesignSystemColors.primaryText(colorScheme))
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                }
                            }
                            .accessibilityIdentifier("assetCurrencyButton")
                            .disabled(protectBankDraft)
                            .accessibilityLabel(currency.isEmpty ? "Select currency required" : "Selected currency \(currency)")
                            .accessibilityHint(assetKind == .fiat ? "Tap to choose a fiat currency" : "Tap to choose a cryptocurrency")
                        }
                        .padding(.vertical, 4)

                        #if os(iOS)
                        if isUITestFlow {
                            TextField("Currency (Test)", text: editableCurrency)
                                .textInputAutocapitalization(.characters)
                                .disableAutocorrection(true)
                                .accessibilityIdentifier("assetCurrencyOverrideField")
                                .padding(.vertical, 4)
                        }
                        #endif

                        if showCurrencyError {
                            Text("Please select a currency")
                                .font(.caption)
                                .foregroundColor(DesignSystemColors.error(colorScheme))
                                .accessibilityLabel("Validation error: Please select a currency")
                        }
                    }
                    .padding(.horizontal, 4)
                    .listRowBackground(DesignSystemColors.card(colorScheme))
                    
                    if assetKind == .crypto {
                        Section(header: HStack {
                            Text("On-Chain Tracking")
                            Text("(Optional)")
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            Spacer()
                        }, footer: VStack(alignment: .leading, spacing: 8) {
                            Text("Add a blockchain address to automatically track balance and transactions.")
                            if !address.isEmpty {
                                Text("Format: \(addressFormatHint)")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                            trackingStatusGuide
                        }) {
                            HStack {
                                Text("Address:")
                                    .accessibilityLabel("Blockchain address")
                                Spacer()
                                TextField(addressPlaceholder, text: $address)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .autocapitalization(.none)
                                    .disableAutocorrection(true)
                                    .frame(maxWidth: 200)
                                    .accessibilityIdentifier("assetAddressField")
                                    .accessibilityLabel("Blockchain address input")
                                    .accessibilityHint("Enter your blockchain address for automatic tracking, or leave empty for manual tracking only")
                                    .onTapGesture {
                                        addressFieldTouched = true
                                    }
                                    .onChange(of: address) { _, _ in
                                        addressFieldTouched = true
                                    }
                            }
                            .padding(.vertical, 4)
                            
                            if !address.isEmpty {
                                HStack {
                                    Text("Chain:")
                                        .accessibilityLabel("Blockchain network")
                                    Spacer()
                                    
                                    Picker("Chain", selection: Binding(
                                        get: { predictedChain?.id ?? chainId ?? "" },
                                        set: { newValue in
                                            if newValue.isEmpty {
                                                chainId = nil
                                            } else {
                                                chainId = newValue
                                                predictedChain = nil
                                            }
                                        }
                                    )) {
                                        Text("Select Chain").tag("")
                                        ForEach(tatumService.supportedChains.filter { $0.chainType == .evm }) { chain in
                                            Text("\(chain.name) (\(chain.nativeCurrencySymbol))").tag(chain.id)
                                        }
                                        ForEach(tatumService.supportedChains.filter { $0.chainType == .utxo }) { chain in
                                            Text("\(chain.name) (\(chain.nativeCurrencySymbol))").tag(chain.id)
                                        }
                                        ForEach(tatumService.supportedChains.filter { $0.chainType == .other }) { chain in
                                            Text("\(chain.name) (\(chain.nativeCurrencySymbol))").tag(chain.id)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .frame(minWidth: 150)
                                    .accessibilityLabel(chainId == nil ? "Select blockchain network required" : "Selected blockchain network")
                                    .accessibilityHint("Choose which blockchain network this address belongs to")
                                }
                                .padding(.vertical, 4)
                                
                                if showChainError {
                                    Text("Please select a blockchain network")
                                        .font(.caption)
                                        .foregroundColor(DesignSystemColors.error(colorScheme))
                                        .accessibilityLabel("Validation error: Please select a blockchain network")
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                        .listRowBackground(DesignSystemColors.card(colorScheme))
                    }
                    
                    if canConnectRevolut {
                        Section("Balance Source") { balanceSource }
                        .padding(.horizontal, 4)
                        .listRowBackground(DesignSystemColors.card(colorScheme))
                    }

                    Section(footer: Text("This asset will be tracked against your goal of \(goal.targetAmount, specifier: "%.2f") \(goal.currency).")) {
                        EmptyView()
                    }
                    .padding(.horizontal, 4)
                }
                .scrollContentBackground(.hidden)
                .background(DesignSystemColors.canvas(colorScheme))
                .padding(.top, 8)
                .navigationTitle("New Asset")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Cancel", action: cancelEditor)
                    }
                    
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: {
                            Task { await saveAsset() }
                        }) {
                            if bankDraft.isSaving {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Text("Save")
                            }
                        }
                        .disabled(!canSave)
                        .accessibilityIdentifier("saveAssetButton")
                        .accessibilityLabel(saveAccessibilityLabel)
                    }
                }
            }

            // NAV-MOD: MOD-01
            .sheet(isPresented: $showingCurrencyPicker) {
                SearchableCurrencyPicker(
                    selectedCurrency: editableCurrency,
                    pickerType: assetKind == .fiat ? .fiat : .crypto,
                    titleOverride: assetKind == .fiat ? "Select Fiat Currency" : "Select Asset Currency",
                    includeBankHoldings: true
                )
            }
#endif
            }
        }
        .background(DesignSystemColors.canvas(colorScheme))
        .tint(DesignSystemColors.link(colorScheme))
        .task {
            validateWritableContext()
            if existingAsset != nil { return }
            if assetKind == .fiat {
                if currencyViewModel.supportedCurrencies.isEmpty {
                    await currencyViewModel.fetchSupportedCurrencies()
                }
            } else {
                if currencyViewModel.coinInfos.isEmpty {
                    await currencyViewModel.fetchCoins()
                }
            }
        }
        .onChange(of: currency) { _, newValue in
            if assetKind == .crypto, !newValue.isEmpty {
                predictChainForCurrency()
            } else {
                predictedChain = nil
                chainId = nil
            }
        }
        .onChange(of: canConnectRevolut) { _, canConnect in
            if !canConnect { changeSource(false) }
        }
        .interactiveDismissDisabled(protectBankDraft)
        .onChange(of: assetKind) { _, newValue in
            if newValue == .fiat {
                address = ""
                chainId = nil
                predictedChain = nil
            }
            currency = ""
            currencySearchText = ""
            currencyFieldTouched = false
            addressFieldTouched = false
            hasAttemptedSubmit = false
            Task {
                if newValue == .fiat {
                    if currencyViewModel.supportedCurrencies.isEmpty {
                        await currencyViewModel.fetchSupportedCurrencies()
                    }
                } else {
                    if currencyViewModel.coinInfos.isEmpty {
                        await currencyViewModel.fetchCoins()
                    }
                }
            }
        }
        .alert("Asset Tracking Help", isPresented: $showingHelp) {
            Button("Got it") { }
        } message: {
            Text("""
                Manual tracking: Add transactions yourself for assets you hold offline, in wallets, or in fiat accounts.

                On-chain tracking: Automatically monitor blockchain addresses for balance and transaction updates \
                (crypto assets only).

                Tracking states: Connecting, Syncing, Connected, Stale, Needs Attention.

                Wallet addresses are optional and become read-only once saved for tracking. If a refresh fails, \
                the last successful balance stays visible while the status changes to Needs Attention.

                You can use both methods for the same crypto asset.
                """)
        }
    }

}

extension AddAssetView {
    private func editForm(_ asset: Asset) -> some View {
        NavigationStack {
            Form {
                LabeledContent("Currency", value: asset.currency)
                Section("Balance Source") { balanceSource }
                if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            }
            .navigationTitle("Edit Asset")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancelEditor) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await saveAsset() } }
                        .disabled(!canSave)
                        .accessibilityIdentifier("saveAssetButton")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }

    private func cancelBankDraft() async -> Bool {
        if let claim = bankDraft.claim, !(await revolut.discardClaim(claim)) {
            errorMessage = revolut.problem
            return false
        }
        bankDraft.claim = nil
        guard await revolut.abandon() else { return false }
        do {
            try revolut.discardDraftKey()
            return true
        } catch {
            errorMessage = "The imported key could not be removed. Retry to close this draft."
            return false
        }
    }

    private func cancelEditor() {
        guard !bankOperationInProgress else { return }
        Task { if await cancelBankDraft() { dismiss() } }
    }

    private func validateWritableContext() {
        do {
            try DIContainer.shared.familyShareAccessGuard.assertOwnerWritable(goal: goal)
        } catch {
            accessErrorMessage = error.localizedDescription
        }
    }
    
    private var validationMessage: String {
        if currency.isEmpty {
            return "Please select a currency"
        }
        if assetKind == .crypto && !address.isEmpty && predictedChain == nil && chainId == nil {
            return "Please select a blockchain network for the address"
        }
        return ""
    }
    
    private var addressPlaceholder: String {
        guard let predicted = predictedChain else {
            return "Enter blockchain address"
        }
        
        switch predicted.chainType {
        case .evm:
            return "0x1234...abcd (40 characters)"
        case .utxo:
            if predicted.id == "bitcoin-mainnet" {
                return "bc1... or 1... or 3... format"
            } else {
                return "Legacy or segwit format"
            }
        case .other:
            if predicted.id == "tron-mainnet" {
                return "T... (34 characters)"
            } else if predicted.id == "solana-mainnet" {
                return "Base58 encoded (32-44 chars)"
            } else {
                return "Network-specific format"
            }
        }
    }
    
    private var addressFormatHint: String {
        guard let predicted = predictedChain else { return "Varies by network" }
        
        switch predicted.chainType {
        case .evm:
            return "Ethereum-style addresses (0x...)"
        case .utxo:
            return predicted.id == "bitcoin-mainnet" ? "Bitcoin address formats" : "UTXO-based address"
        case .other:
            return "\(predicted.name) native format"
        }
    }
    
    @MainActor
    private func selectBankAccount(currency: String, service: any AssetMutationServiceProtocol) async throws {
        guard bankSelectionMatches(currency) else {
            throw PersistenceMutationError.validationFailed("Choose a Revolut account in the asset’s currency.")
        }
        guard let account = bankDraft.selectedAccount, revolut.localAssetLink == nil else { return }
        let assignments: [UUID: Int64]?
        if let existingAsset, revolut.cloudBalance == nil {
            assignments = try service.revolutBindingAssignments(for: existingAsset)
        } else {
            assignments = nil
        }
        let sessionID = revolut.consent?.id
        await revolut.select(account, initialAssignments: assignments)
        if let link = revolut.localAssetLink, link.sessionID == sessionID { bankDraft.claim = link }
    }

    @MainActor
    private func saveAsset() async {
        guard canSave else { return }
        hasAttemptedSubmit = true
        bankDraft.isSaving = true
        errorMessage = nil
        defer { bankDraft.isSaving = false }
        let useRevolut = bankDraft.useRevolut
        let expectedCurrency = bankCurrency
        let finalAddress: String?
        let finalChainId: String?
        if assetKind == .fiat {
            finalAddress = nil
            finalChainId = nil
        } else {
            finalAddress = address.isEmpty ? nil : address.trimmingCharacters(in: .whitespacesAndNewlines)
            finalChainId = predictedChain?.id ?? chainId
        }
        
        if let addr = finalAddress, let chainId = finalChainId {
            do {
                try BalanceRouteResolver.validateTrackedAsset(
                    chainId: chainId,
                    symbol: currency,
                    chainService: ChainService.shared
                )
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            if !isValidAddress(addr, for: chainId) {
                errorMessage = "Invalid address format for selected blockchain network. Please check the address and try again."
                return
            }
        }
        
        do {
            let service = DIContainer.shared.makeAssetMutationService(modelContext: modelContext)
            if useRevolut {
                try await selectBankAccount(currency: expectedCurrency, service: service)
                let unchanged = existingAsset?.isRevolutBacked == true
                    && bankDraft.selectedAccount == nil && bankDraft.claim == nil
                guard unchanged || revolut.canReadBank else {
                    errorMessage = revolut.problem ?? "Confirm the Revolut account before saving."
                    return
                }
            } else if existingAsset?.isRevolutBacked == true {
                revolut.load()
                await revolut.reloadCloud()
                guard revolut.cloudReady, revolut.localAssetLink != nil || revolut.cloudBalance == nil else {
                    errorMessage = "Disconnect Revolut on the device that updates this asset."
                    return
                }
                if revolut.localAssetLink != nil {
                    await revolut.disconnect()
                    guard revolut.localAssetLink == nil else {
                        errorMessage = revolut.problem
                        return
                    }
                }
            }
            if useRevolut || existingAsset?.isRevolutBacked == true {
                await RevolutAssetBalances.shared.reload(assetID: revolut.assetID)
            }
            if useRevolut, !bankSelectionMatches(expectedCurrency) {
                throw PersistenceMutationError.validationFailed("The asset currency changed. Choose its Revolut account again.")
            }
            if let existingAsset {
                if existingAsset.isRevolutBacked != useRevolut {
                    try await service.setRevolutBacked(useRevolut, for: existingAsset)
                }
            } else {
                _ = try await service.createAsset(currency: currency.uppercased(), address: finalAddress, chainId: finalChainId,
                                                  goal: goal, id: revolut.assetID, revolutBacked: useRevolut)
            }
            bankDraft.claim = nil
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            if bankDraft.claim != nil { _ = await cancelBankDraft() }
        }
    }
    
    private func isValidAddress(_ address: String, for chainId: String) -> Bool {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chain = tatumService.supportedChains.first(where: { $0.id == chainId }) else {
            return false
        }
        
        switch chain.chainType {
        case .evm:
            // Ethereum-style addresses start with 0x and are 42 characters total
            return trimmedAddress.hasPrefix("0x") && trimmedAddress.count == 42
        case .utxo:
            if chainId == "bitcoin-mainnet" {
                // Bitcoin addresses can be legacy (1...), script (3...), or bech32 (bc1...)
                return trimmedAddress.hasPrefix("1") || trimmedAddress.hasPrefix("3") || trimmedAddress.hasPrefix("bc1")
            }
            return trimmedAddress.count > 20 // Basic length check for other UTXO chains
        case .other:
            if chainId == "tron-mainnet" {
                // Tron addresses start with T and are 34 characters
                return trimmedAddress.hasPrefix("T") && trimmedAddress.count == 34
            } else if chainId == "solana-mainnet" {
                // Solana addresses are base58 encoded, typically 32-44 characters
                return trimmedAddress.count >= 32 && trimmedAddress.count <= 44
            }
            return trimmedAddress.count > 10 // Basic validation for other chains
        }
    }
    
    private func predictChainForCurrency() {
        let predicted = tatumService.predictChain(for: currency)
        if predicted != nil {
            predictedChain = predicted
            chainId = nil
        } else {
            predictedChain = nil
        }
    }
}
