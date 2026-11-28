import SwiftUI

enum CashFlowCurrency: String {
    case eur = "EUR"
    case usdt = "USDT"
}

struct CashFlowPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(isEnabled ? CashFlowTheme.ink : Color.secondary)
            .contentShape(Rectangle())
            .background {
                let shape = RoundedRectangle(cornerRadius: 12)
                if !isEnabled {
                    shape.fill(.quaternary)
                } else if contrast == .increased || reduceTransparency || configuration.isPressed {
                    shape.fill(CashFlowTheme.amber)
                } else {
                    CashFlowTheme.primaryButtonSurface(shape)
                }
            }
    }
}

struct CashFlowHero: View {
    let title: String
    let amount: String
    var currency: CashFlowCurrency?
    var detail: String?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                icon
                contents
            }
            VStack(alignment: .leading, spacing: 8) {
                icon
                contents
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cashFlowCard(emphasized: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        if let currency {
            CashFlowAssetIcon(currency: currency)
        }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(amount)
                .font(.largeTitle.bold())
                .monospacedDigit()
                .foregroundStyle(scheme == .dark ? CashFlowTheme.amberHighlight : CashFlowTheme.daylightAmount)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct CashFlowAssetIcon: View {
    let currency: CashFlowCurrency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            switch currency {
            case .eur: banknotes
            case .usdt: battery
            }
        }
            .foregroundStyle(ink)
            .frame(width: 46, height: 46)
            .background(tint, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(ink, lineWidth: 1)
                }
            }
            .accessibilityHidden(true)
    }

    private var battery: some View {
        HStack(spacing: 2) {
            HStack(spacing: 2) {
                ForEach(0..<3) { _ in
                    RoundedRectangle(cornerRadius: 1.25).frame(width: 4, height: 9)
                }
            }
            .padding(3)
            .background {
                RoundedRectangle(cornerRadius: 3).strokeBorder(lineWidth: 2)
                    .padding(-1)
            }
            Capsule().frame(width: 2, height: 6)
        }
    }

    private var banknotes: some View {
        ZStack(alignment: .topLeading) {
            Path { line in
                line.move(to: CGPoint(x: 5, y: 5))
                line.addLine(to: CGPoint(x: 5, y: 3))
                line.addQuadCurve(to: CGPoint(x: 7, y: 1), control: CGPoint(x: 5, y: 1))
                line.addLine(to: CGPoint(x: 26, y: 1))
                line.addQuadCurve(to: CGPoint(x: 28, y: 3), control: CGPoint(x: 28, y: 1))
                line.addLine(to: CGPoint(x: 28, y: 13))
                line.addQuadCurve(to: CGPoint(x: 26, y: 15), control: CGPoint(x: 28, y: 15))
                line.addLine(to: CGPoint(x: 24, y: 15))
            }
            .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(lineWidth: 1.8)
                .frame(width: 24, height: 15)
                .offset(y: 5)
            Circle()
                .strokeBorder(lineWidth: 1.8)
                .frame(width: 7, height: 7)
                .offset(x: 8.5, y: 9)
        }
        .frame(width: 30, height: 21)
    }

    private var ink: Color { CashFlowTheme.assetInk(currency, scheme: scheme) }

    private var tint: Color { ink.opacity(scheme == .dark ? 0.18 : 0.10) }
}

private struct CashFlowCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let emphasized: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: emphasized ? 18 : 14)
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let flat = scheme == .dark ? CashFlowTheme.midnightCard : CashFlowTheme.daylightCard
                if contrast == .increased || reduceTransparency || !emphasized {
                    shape.fill(flat)
                } else {
                    shape.fill(
                        LinearGradient(
                            colors: scheme == .dark ? [CashFlowTheme.midnightCard, CashFlowTheme.midnight] : [.white, flat],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        )
                    )
                    .overlay {
                        shape.fill(
                            RadialGradient(
                                colors: [CashFlowTheme.amber.opacity(0.12), .clear],
                                center: .bottomLeading,
                                startRadius: 0,
                                endRadius: 160
                            )
                        )
                    }
                }
            }
            .overlay {
                let rim = scheme == .dark ? CashFlowTheme.coolRim : (emphasized ? CashFlowTheme.amberShade : .secondary)
                shape.strokeBorder(contrast == .increased ? Color.primary : rim.opacity(0.25), lineWidth: 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func cashFlowCard(emphasized: Bool = false) -> some View {
        modifier(CashFlowCardModifier(emphasized: emphasized))
    }

    @ViewBuilder
    func cashFlowDecimalKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
