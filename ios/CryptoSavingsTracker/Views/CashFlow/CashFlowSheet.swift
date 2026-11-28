import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif

enum CashFlowRoute: Identifiable {
    case salary(assetID: UUID? = nil, transactionID: UUID? = nil)
    case replacement(
        goalID: UUID? = nil,
        cashAssetID: UUID? = nil,
        amount: Decimal? = nil,
        fromPlan: Bool = false,
        sourceAssetID: UUID? = nil,
        cashShortfall: Decimal? = nil
    )
    case exchange(
        assetID: UUID? = nil, transactionID: UUID? = nil, operationID: UUID? = nil,
        preferredDestination: CashFlowDestination? = nil, cashAssetID: UUID? = nil
    )

    var id: String {
        switch self {
        case .salary: "salary"
        case .replacement: "replacement"
        case .exchange: "exchange"
        }
    }
}

struct CashFlowSheet: View {
    let route: CashFlowRoute

    var body: some View {
        NavigationStack {
            switch route {
            case let .salary(assetID, transactionID):
                CashFlowSalaryForm(assetID: assetID, transactionID: transactionID)
            case let .replacement(goalID, cashAssetID, amount, fromPlan, sourceAssetID, cashShortfall):
                CashFlowReplacementForm(
                    goalID: goalID, cashAssetID: cashAssetID, suggestedAmount: amount,
                    fromPlan: fromPlan, sourceAssetID: sourceAssetID, cashShortfall: cashShortfall
                )
            case let .exchange(assetID, transactionID, operationID, preferredDestination, cashAssetID):
                CashFlowExchangeForm(
                    assetID: assetID, transactionID: transactionID, operationID: operationID,
                    preferredDestination: preferredDestination, cashAssetID: cashAssetID
                )
            }
        }
        #if os(iOS)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(DesignSystemLayout.sheetCornerRadius)
        #elseif os(macOS)
        .frame(idealWidth: 540, minHeight: 440, idealHeight: 690, maxHeight: 780)
        #endif
    }
}

struct CashFlowForm<Content: View, Footer: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var showDiscard = false

    let title: String
    let dirty: Bool
    let busy: Bool
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14, content: content)
                .frame(maxWidth: 620)
                .padding(16)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
        }
        .disabled(busy)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8, content: footer)
                .frame(maxWidth: 620)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(DesignSystemColors.canvas(scheme))
        }
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .background(DesignSystemColors.canvas(scheme).ignoresSafeArea())
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    if dirty { showDiscard = true } else { dismiss() }
                }
                .disabled(busy)
            }
            #if os(iOS)
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .accessibilityHint("Closes the keyboard")
            }
            #endif
        }
        .confirmationDialog("Discard changes?", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
        .interactiveDismissDisabled(dirty || busy)
    }
}

struct CashFlowPicker<Item: Identifiable>: View where Item.ID: Hashable {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    let title: String
    let items: [Item]
    let selectedID: Item.ID?
    let label: (Item) -> String
    let detail: (Item) -> String?
    let onSelect: (Item) -> Void

    var body: some View {
        List(items) { item in
            Button {
                onSelect(item)
                dismiss()
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label(item)).foregroundStyle(.primary)
                        if let text = detail(item) {
                            Text(text).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if item.id == selectedID {
                        Image(systemName: "checkmark")
                            .foregroundStyle(DesignSystemColors.link(scheme))
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(item.id == selectedID ? .isSelected : [])
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("No matching entries", systemImage: "tray")
            }
        }
        .navigationTitle(title)
    }
}

struct CashFlowPickerRow: View {
    let label: String
    let selection: String
    var currency: CashFlowCurrency?

    var body: some View {
        HStack(spacing: 12) {
            if let currency { CashFlowAssetIcon(currency: currency) }
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(selection).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct CashFlowAmountField: View {
    let title: String
    private let currencyCode: String
    private let icon: CashFlowCurrency
    @Binding var input: String
    var emphasized: Bool
    var optional: Bool
    @FocusState private var focused: Bool
    @Environment(\.locale) private var locale

    init(title: String, currency: CashFlowCurrency, input: Binding<String>,
         emphasized: Bool = false, optional: Bool = false) {
        self.init(title: title, currencyCode: currency.rawValue, icon: currency, input: input,
                  emphasized: emphasized, optional: optional)
    }

    init(title: String, cashCurrency: String, input: Binding<String>, emphasized: Bool = false) {
        self.init(title: title, currencyCode: cashCurrency, icon: .eur, input: input,
                  emphasized: emphasized, optional: false)
    }

    private init(title: String, currencyCode: String, icon: CashFlowCurrency, input: Binding<String>,
                 emphasized: Bool, optional: Bool) {
        self.title = title
        self.currencyCode = currencyCode.uppercased()
        self.icon = icon
        self._input = input
        self.emphasized = emphasized
        self.optional = optional
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                if emphasized { CashFlowAssetIcon(currency: icon) }
                TextField(title, text: $input, prompt: Text(optional ? "Optional" : "0"))
                    .textFieldStyle(.roundedBorder)
                    .font(emphasized ? .title2 : .body)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .designSystemDecimalKeyboard()
                    .focused($focused)
                    .frame(minHeight: 44)
                    .accessibilityLabel(Text("\(title), \(currencyCode)"))
                Text(currencyCode)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if !input.trimmingCharacters(in: .whitespaces).isEmpty,
               let failure = MoneyInputParser.parse(rawText: input, currency: currencyCode, locale: locale).failure {
                CashFlowNotice(message: failure.message, symbol: "exclamationmark.circle", warning: true)
            }
        }
    }
}

struct CashFlowNotice: View {
    @Environment(\.colorScheme) private var scheme
    let message: String
    var symbol = "info.circle"
    var warning = false

    var body: some View {
        Label(message, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(warning ? DesignSystemColors.warning(scheme) : DesignSystemColors.secondaryText(scheme))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

enum CashFlowText {
    static func format(_ amount: Decimal, as currency: CashFlowCurrency, locale: Locale = .current) -> String {
        if currency == .eur {
            return amount.formatted(.currency(code: currency.rawValue).locale(locale))
        }
        return "\(input(amount, as: currency, locale: locale)) USDT"
    }

    static func input(_ amount: Decimal, as currency: CashFlowCurrency, locale: Locale = .current) -> String {
        let units = MoneyQuantizer.minorUnits(for: currency.rawValue)
        return amount.formatted(.number.precision(.fractionLength(0...units)).locale(locale))
    }

    static func format(_ amount: Decimal, currencyCode: String, locale: Locale = .current) -> String {
        let code = currencyCode.uppercased()
        let units = MoneyQuantizer.minorUnits(for: code)
        let minimum = Asset.isFiatCurrency(code) ? units : 0
        let value = amount.formatted(.number.precision(.fractionLength(minimum...units)).locale(locale))
        return "\(value) \(code)"
    }

    static func input(_ amount: Decimal, currencyCode: String, locale: Locale = .current) -> String {
        let units = MoneyQuantizer.minorUnits(for: currencyCode)
        return amount.formatted(.number.grouping(.never).precision(.fractionLength(0...units)).locale(locale))
    }

    static func amount(_ input: String, as currency: CashFlowCurrency, locale: Locale = .current) -> Decimal? {
        MoneyInputParser.parse(rawText: input, currency: currency.rawValue, locale: locale).amount?.value
    }

    static func asset(_ asset: Asset) -> String {
        guard let address = asset.address, !address.isEmpty,
              let chain = asset.chainId, !chain.isEmpty else {
            return "\(asset.currency.uppercased()) · Manual · \(asset.id.uuidString.prefix(8))"
        }

        let shortAddress = address.count > 16 ? "\(address.prefix(8))…\(address.suffix(5))" : address
        return "\(asset.currency.uppercased()) · \(network(chain)) · \(shortAddress)"
    }

    static func movement(_ transaction: Transaction) -> String {
        let currency: CashFlowCurrency = transaction.asset?.currency.uppercased() == "EUR" ? .eur : .usdt
        return "\(format(Decimal(abs(transaction.amount)), as: currency)) · \(transaction.date.formatted(date: .abbreviated, time: .omitted))"
    }

    private static func network(_ identifier: String) -> String {
        switch identifier.uppercased() {
        case "ETH", "ETHEREUM": "Ethereum"
        case "TRON", "TRX": "Tron"
        case "POLYGON", "MATIC": "Polygon"
        case "SOL", "SOLANA": "Solana"
        default: identifier
        }
    }
}
