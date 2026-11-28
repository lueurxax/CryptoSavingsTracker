import SwiftUI

enum CashFlowCurrency: String {
    case eur = "EUR"
    case usdt = "USDT"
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
        .designSystemCard(.featured)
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
                .foregroundStyle(DesignSystemColors.secondaryText(scheme))
            Text(amount)
                .designSystemAmount()
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(DesignSystemColors.secondaryText(scheme))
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

    private var ink: Color {
        CashFlowTheme.assetInk(currency, scheme: scheme)
    }

    private var tint: Color { ink.opacity(scheme == .dark ? 0.18 : 0.10) }
}
