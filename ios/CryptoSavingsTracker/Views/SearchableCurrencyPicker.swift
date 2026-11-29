    //
    //  SearchableCurrencyPicker.swift
    //  CryptoSavingsTracker
    //
    //  Created by user on 26/07/2025.
    //

import SwiftUI
import Foundation

enum CurrencyPickerType {
    case fiat // For goals - shows fiat currencies like USD, EUR
    case crypto // For assets - shows crypto currencies like BTC, ETH
}

struct SearchableCurrencyPicker: View {
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var currencyViewModel = CurrencyViewModel()
    @Binding var selectedCurrency: String
    @Environment(\.dismiss) private var dismiss
    
    let pickerType: CurrencyPickerType
    let titleOverride: String?
    let includeBankHoldings: Bool
    
    @State private var searchText = ""
    @State private var visibleCount: Int = 100
    #if !os(macOS)
    @FocusState private var searchFieldFocused: Bool
    @State private var autoPicked = false
    #if DEBUG
    private let isUITest = UITestFlags.isEnabled
    #else
    private let isUITest = false
    #endif
    #endif
    
    init(selectedCurrency: Binding<String>, pickerType: CurrencyPickerType = .crypto, titleOverride: String? = nil,
         includeBankHoldings: Bool = false) {
        self._selectedCurrency = selectedCurrency
        self.pickerType = pickerType
        self.titleOverride = titleOverride
        self.includeBankHoldings = includeBankHoldings
    }
    
    private var fiatCurrencyInfos: [CoinInfo] {
        let quotes = currencyViewModel.supportedCurrencies
        return includeBankHoldings ? CurrencySearch.fiatCatalog(from: quotes) : CurrencySearch.fiatCoins(from: quotes)
    }

    private var currentSelection: CoinInfo? {
        let candidates = pickerType == .fiat ? fiatCurrencyInfos : currencyViewModel.coinInfos
        return candidates.first(where: { $0.symbol.uppercased() == selectedCurrency.uppercased() })
    }

    private var filteredAll: [CoinInfo] {
        let candidates = pickerType == .fiat ? fiatCurrencyInfos : currencyViewModel.coinInfos
        if searchText.isEmpty {
            return candidates.sorted { $0.symbol.lowercased() < $1.symbol.lowercased() }
        }
        return CurrencySearch.rankedMatches(
            in: candidates,
            query: searchText,
            localizedSymbolOnly: pickerType == .fiat
        )
    }

    private var filteredCoins: [CoinInfo] {
        Array(filteredAll.prefix(visibleCount))
    }

    private var hasAvailableCurrencies: Bool {
        pickerType == .fiat ? !fiatCurrencyInfos.isEmpty : !currencyViewModel.coinInfos.isEmpty
    }
    
    private func loadMore() {
        guard visibleCount < filteredAll.count else { return }
        visibleCount = min(visibleCount + 100, filteredAll.count)
    }

    private func reloadCurrencies() {
        Task {
            if pickerType == .fiat {
                await currencyViewModel.fetchSupportedCurrencies()
            } else {
                await currencyViewModel.fetchCoins()
            }
        }
    }

    @ViewBuilder
    private var unavailableCurrenciesState: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title3)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            Text("Couldn't load currencies")
                .font(.subheadline)
                .fontWeight(.semibold)
            Text("Check your connection and try again.")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .multilineTextAlignment(.center)
            Button("Retry", action: reloadCurrencies)
                .designSystemSecondaryButton()
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding(.vertical, 8)
    }
    
    var body: some View {
        VStack(spacing: 0) {
                // Header
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .accessibilityIdentifier("currencyCancelButton")
                
                Spacer()
                Text(titleOverride ?? (pickerType == .fiat ? "Select Goal Currency" : "Select Asset Currency"))
                    .font(.headline)
                    .fontWeight(.semibold)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .accessibilityIdentifier("currencyDoneButton")
            }
            .padding(DesignSystemLayout.contentInset)
            
            Divider()
            
                // Search Field
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                TextField(pickerType == .fiat ? "Search fiat currencies..." : "Search cryptocurrencies...", text: $searchText)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .accessibilityIdentifier("currencySearchField")
                    #if !os(macOS)
                    .focused($searchFieldFocused)
                    #endif
                if !searchText.isEmpty {
                    Button("Clear") {
                        searchText = ""
                    }
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
            .padding(DesignSystemLayout.contentInset)
            
#if os(macOS)
            ScrollView {
                VStack(spacing: 0) {
                        // Current Selection section
                    if !selectedCurrency.isEmpty {
                        Text("Current Selection")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .padding(.horizontal)
                            .padding(.top, 8)
                        if let selectedCoin = currentSelection {
                            Button {
                                // Already selected, just dismiss
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(selectedCoin.symbol.uppercased())
                                            .font(.headline)
                                            .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                        Text(selectedCoin.name)
                                            .font(.caption)
                                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    }
                                    Spacer()
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(DesignSystemColors.success(colorScheme))
                                }
                                .padding(.horizontal)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    
                        // Available Currencies section
                    Text(pickerType == .fiat ? "Available Fiat Currencies" : "Available Cryptocurrencies")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .padding(.horizontal)
                        .padding(.top, 8)
                    LazyVStack(spacing: 0) {
                        if currencyViewModel.isLoading {
                            HStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                            .padding(.vertical, 16)
                        } else if !hasAvailableCurrencies {
                            unavailableCurrenciesState
                        } else if filteredCoins.isEmpty {
                            EmptyStateView.noSearchResults(query: searchText, onClearSearch: {
                                searchText = ""
                            })
                            .frame(height: 200)
                            .padding(.vertical, 8)
                        } else {
                            ForEach(filteredCoins, id: \.id) { coin in
                                Button {
                                    selectedCurrency = coin.symbol.uppercased()
                                    #if !os(macOS)
                                    searchFieldFocused = false
                                    DispatchQueue.main.async {
                                        dismiss()
                                    }
                                    #else
                                    dismiss()
                                    #endif
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(coin.symbol.uppercased())
                                                .font(.headline)
                                                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                            Text(coin.name)
                                                .font(.caption)
                                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                        }
                                        Spacer()
                                        if coin.symbol.uppercased() == selectedCurrency.uppercased() {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(DesignSystemColors.success(colorScheme))
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .padding(.horizontal)
                                    .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                            if visibleCount < filteredAll.count {
                                HStack {
                                    Spacer()
                                    ProgressView()
                                        .onAppear(perform: loadMore)
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }
                        }
                    }
                }
            }
#else
                // Content
            List {
                if !selectedCurrency.isEmpty {
                    Section("Current Selection") {
                        if let selectedCoin = currentSelection {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(selectedCoin.symbol.uppercased())
                                        .font(.headline)
                                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                    Text(selectedCoin.name)
                                        .font(.caption)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                }
                                Spacer()
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(DesignSystemColors.success(colorScheme))
                            }
                        }
                    }
                }
                
                Section(pickerType == .fiat ? "Available Fiat Currencies" : "Available Cryptocurrencies") {
                    if currencyViewModel.isLoading {
                        HStack {
                            ProgressView()
                                .scaleEffect(0.8)
                            Text("Loading currencies...")
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                        .padding(.vertical, 8)
                    } else if !hasAvailableCurrencies {
                        unavailableCurrenciesState
                            .listRowSeparator(.hidden)
                    } else if filteredCoins.isEmpty && !searchText.isEmpty {
                        EmptyStateView.noSearchResults(query: searchText, onClearSearch: {
                            searchText = ""
                        })
                        .frame(height: 200)
                        .padding(.vertical, 8)
                    } else {
                        ForEach(filteredCoins, id: \.id) { coin in
                            Button {
                                selectedCurrency = coin.symbol.uppercased()
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(coin.symbol.uppercased())
                                            .font(.headline)
                                            .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                        Text(coin.name)
                                            .font(.caption)
                                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    }
                                    Spacer()
                                    if coin.symbol.uppercased() == selectedCurrency.uppercased() {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(DesignSystemColors.success(colorScheme))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("currencyCell-\(coin.symbol.uppercased())")
                            .buttonStyle(.plain)
                            .listRowBackground(DesignSystemColors.card(colorScheme))
                        }
                        
                        if visibleCount < filteredAll.count {
                            HStack {
                                Spacer()
                                ProgressView()
                                    .onAppear(perform: loadMore)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
#endif
        }
        .background(DesignSystemColors.canvas(colorScheme))
        .tint(DesignSystemColors.link(colorScheme))
#if os(macOS)
        .frame(minWidth: 390, minHeight: 450)
#else
        .onAppear {
            // Keep keyboard ready for quick filtering in tests, but ensure it can resign cleanly
            searchFieldFocused = true
        }
        .onChange(of: filteredCoins.count) { _, _ in
            guard isUITest, !autoPicked, pickerType == .fiat, selectedCurrency.isEmpty else { return }
            
            let searchUpper = searchText.uppercased()
            // Prefer exact symbol match if user typed one (e.g., USD)
            if !searchUpper.isEmpty,
               let exact = filteredCoins.first(where: { $0.symbol.uppercased() == searchUpper }) {
                autoPicked = true
                selectedCurrency = exact.symbol.uppercased()
                searchFieldFocused = false
                DispatchQueue.main.async { dismiss() }
                return
            }
            
            // If only one option is visible, pick it to unblock automation
            if filteredCoins.count == 1, let firstSymbol = filteredCoins.first?.symbol {
                autoPicked = true
                selectedCurrency = firstSymbol.uppercased()
                searchFieldFocused = false
                DispatchQueue.main.async { dismiss() }
            }
        }
        .onChange(of: selectedCurrency) { _, _ in
            // Safety net: if selection is programmatically set, close the sheet
            searchFieldFocused = false
            DispatchQueue.main.async {
                dismiss()
            }
        }
        #endif
        .task {
            if pickerType == .fiat {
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
}
