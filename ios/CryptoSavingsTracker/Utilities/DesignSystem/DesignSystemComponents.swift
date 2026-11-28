import SwiftUI

enum DesignSystemLayout {
    static let contentInset: CGFloat = 16
    static let sheetCornerRadius: CGFloat = 24
}

struct DesignSystemPrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    var expands = true

    private var minimumHeight: CGFloat {
        #if os(macOS)
        expands ? 48 : 32
        #else
        48
        #endif
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)

        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DesignSystemLayout.contentInset)
            .padding(.vertical, expands ? 11 : 6)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: minimumHeight)
            .foregroundStyle(isEnabled ? DesignSystemColors.onPrimary : DesignSystemColors.disabledText(scheme))
            .background {
                if !isEnabled {
                    shape.fill(DesignSystemColors.card(scheme))
                } else if configuration.isPressed {
                    shape.fill(DesignSystemColors.amberPressed)
                } else if contrast == .increased || reduceTransparency {
                    shape.fill(DesignSystemColors.amber)
                } else {
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: DesignSystemColors.amberHighlight, location: 0),
                                .init(color: DesignSystemColors.amber, location: 0.6),
                                .init(color: DesignSystemColors.amberPressed, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: DesignSystemColors.amber.opacity(0.22), radius: 6, y: 3)
                }
            }
            .overlay {
                if isEnabled && contrast == .increased && scheme == .light {
                    shape.strokeBorder(DesignSystemColors.onPrimary, lineWidth: 1)
                }
            }
            .overlay {
                if isEnabled && isFocused {
                    RoundedRectangle(cornerRadius: 15)
                        .strokeBorder(DesignSystemColors.link(scheme), lineWidth: 2)
                        .padding(-3)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
    }
}

enum DesignSystemCardRole {
    case card
    case groupedFields
    case featured

    fileprivate var cornerRadius: CGFloat {
        switch self {
        case .card: 12
        case .groupedFields: 14
        case .featured: 18
        }
    }
}

private struct DesignSystemCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let role: DesignSystemCardRole

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: role.cornerRadius)
        let usesGlass = role == .featured && contrast != .increased && !reduceTransparency

        content
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if usesGlass {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                DesignSystemColors.elevatedSurface(scheme),
                                scheme == .dark ? DesignSystemColors.canvas(scheme) : DesignSystemColors.card(scheme)
                            ],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        )
                    )
                    .overlay {
                        shape.fill(
                            RadialGradient(
                                colors: [DesignSystemColors.amber.opacity(0.12), .clear],
                                center: .bottomLeading,
                                startRadius: 0,
                                endRadius: 160
                            )
                        )
                    }
                } else {
                    shape.fill(solidFill)
                }
            }
            .overlay {
                shape.strokeBorder(border, lineWidth: 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
    }

    private var solidFill: Color {
        role == .groupedFields ? DesignSystemColors.card(scheme) : DesignSystemColors.elevatedSurface(scheme)
    }

    private var border: Color {
        if contrast == .increased {
            return DesignSystemColors.primaryText(scheme)
        }
        return role == .featured ? DesignSystemColors.featuredRim(scheme) : DesignSystemColors.surfaceStroke(scheme)
    }
}

private struct DesignSystemAmountModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    let font: Font

    func body(content: Content) -> some View {
        content
            .font(font)
            .monospacedDigit()
            .foregroundStyle(DesignSystemColors.emphasis(scheme))
    }
}

private struct DesignSystemSecondaryButtonModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .buttonStyle(.bordered)
            .tint(DesignSystemColors.primaryText(scheme))
            #if !os(macOS)
            .controlSize(.large)
            #endif
    }
}

extension View {
    func designSystemCard(_ role: DesignSystemCardRole = .card) -> some View {
        modifier(DesignSystemCardModifier(role: role))
    }

    func designSystemAmount(_ font: Font = .largeTitle.bold()) -> some View {
        modifier(DesignSystemAmountModifier(font: font))
    }

    func designSystemSecondaryButton() -> some View {
        modifier(DesignSystemSecondaryButtonModifier())
    }

    @ViewBuilder
    func designSystemDecimalKeyboard() -> some View {
        #if os(iOS) || os(visionOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
