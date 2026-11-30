import SwiftUI

enum DesignSystemLayout {
    static let contentInset = DesignSystemSpacing.section
    static let sheetCornerRadius: CGFloat = 24
}

#if os(macOS) || os(iOS)
struct DesignSystemSheetActions<Cancel: View, Primary: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    var allowsDefaultAction = true
    @ViewBuilder var cancel: () -> Cancel
    @ViewBuilder var primary: () -> Primary

    var body: some View {
        actionRow
            .padding(.horizontal, DesignSystemLayout.contentInset)
            .padding(.vertical, verticalInset)
            .background(surface)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(DesignSystemColors.surfaceStroke(colorScheme))
                    .frame(height: 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private var actionRow: some View {
        #if os(macOS)
        HStack(spacing: DesignSystemSpacing.row) {
            Spacer()
            cancel()
                .designSystemSecondaryButton()
                .keyboardShortcut(.cancelAction)
            primary()
                .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                .keyboardShortcut(allowsDefaultAction ? .defaultAction : nil)
        }
        #else
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: DesignSystemSpacing.compact))
            : AnyLayout(HStackLayout(spacing: DesignSystemSpacing.row))
        layout {
            cancel()
                .designSystemSecondaryButton()
            primary()
                .buttonStyle(DesignSystemPrimaryButtonStyle())
        }
        #endif
    }

    private var verticalInset: CGFloat {
        #if os(macOS)
        DesignSystemLayout.contentInset
        #else
        DesignSystemSpacing.compact
        #endif
    }

    private var surface: Color {
        #if os(macOS)
        DesignSystemColors.card(colorScheme)
        #else
        DesignSystemColors.elevatedSurface(colorScheme)
        #endif
    }
}
#endif

struct DesignSystemPrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    var expands = true

    private var minimumHeight: CGFloat {
        #if os(macOS)
        expands ? 48 : 32
        #else
        48
        #endif
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DesignSystemTypography.action)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DesignSystemLayout.contentInset)
            .padding(.vertical, expands ? 11 : 6)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: minimumHeight)
            .foregroundStyle(isEnabled ? DesignSystemColors.onPrimary : DesignSystemColors.disabledText(scheme))
            .background(fill(isPressed: configuration.isPressed), in: Capsule())
            .overlay {
                if isEnabled && contrast == .increased && scheme == .light {
                    Capsule()
                        .strokeBorder(DesignSystemColors.onPrimary, lineWidth: 1)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .modifier(DesignSystemActionFocusRing())
            .contentShape(Rectangle())
    }

    private func fill(isPressed: Bool) -> Color {
        guard isEnabled else { return DesignSystemColors.card(scheme) }
        return isPressed ? DesignSystemColors.amberPressed : DesignSystemColors.amber
    }
}

extension EnvironmentValues {
    var designSystemUsesFloatingPrimaryGlass: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            return isEnabled && !accessibilityReduceTransparency && colorSchemeContrast != .increased
        }
        #endif
        return false
    }
}

/// A compact primary action that floats above scrolling content.
struct DesignSystemFloatingPrimaryButton<Label: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.designSystemUsesFloatingPrimaryGlass) private var usesGlass

    private let action: () -> Void
    private let label: Label

    init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 26.0, *), usesGlass {
            let tint = DesignSystemColors.amberGlassTint(scheme).opacity(0.84)
            Button(action: action) {
                label.foregroundStyle(DesignSystemColors.onPrimary)
            }
            .font(DesignSystemTypography.action)
            .buttonStyle(.glass(.clear.tint(tint)))
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .overlay {
                Capsule()
                    .strokeBorder(glassRim, lineWidth: 1.25)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .platformTouchTarget()
        } else {
            solidButton
        }
        #else
        solidButton
        #endif
    }

    private var solidButton: some View {
        Button(action: action) { label }
            .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
    }

    private var glassRim: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: DesignSystemColors.amberHighlight, location: 0),
                .init(color: DesignSystemColors.amberHighlight.opacity(0.70), location: 0.26),
                .init(color: DesignSystemColors.amberPressed.opacity(0.52), location: 0.58),
                .init(color: DesignSystemColors.amberHighlight.opacity(0.92), location: 0.91),
                .init(color: DesignSystemColors.amberHighlight.opacity(0.56), location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

private struct DesignSystemActionFocusRing: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content.overlay {
            if isEnabled && isFocused {
                Capsule()
                    .strokeBorder(DesignSystemColors.link(scheme), lineWidth: 2)
                    .padding(-3)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct DesignSystemCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let role: DesignSystemCardRole
    let isSelected: Bool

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
                shape.strokeBorder(border, lineWidth: isSelected ? 2 : 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
    }

    private var solidFill: Color {
        role == .groupedFields ? DesignSystemColors.card(scheme) : DesignSystemColors.elevatedSurface(scheme)
    }

    private var border: Color {
        if isSelected { return DesignSystemColors.link(scheme) }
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

private struct DesignSystemSecondaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    private var minimumHeight: CGFloat {
        #if os(macOS)
        controlSize == .mini || controlSize == .small ? 26 : 32
        #else
        44
        #endif
    }

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = isEnabled && configuration.isPressed

        configuration.label
            .multilineTextAlignment(.center)
            .padding(.horizontal, DesignSystemSpacing.row)
            .padding(.vertical, 4)
            .frame(minHeight: minimumHeight)
            .foregroundStyle(foreground(for: configuration.role))
            .background(isPressed ? DesignSystemColors.secondaryActionPressed(scheme) : Color.clear, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(outline(isPressed: isPressed), lineWidth: 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .modifier(DesignSystemActionFocusRing())
            .contentShape(Rectangle())
    }

    private func foreground(for role: ButtonRole?) -> Color {
        guard isEnabled else { return DesignSystemColors.disabledText(scheme) }
        return role == .destructive ? DesignSystemColors.error(scheme) : DesignSystemColors.primaryText(scheme)
    }

    private func outline(isPressed: Bool) -> Color {
        guard isEnabled else { return DesignSystemColors.surfaceStroke(scheme) }
        if isPressed || contrast == .increased { return DesignSystemColors.primaryText(scheme) }
        return DesignSystemColors.secondaryActionStroke(scheme)
    }
}

extension View {
    func designSystemCard(_ role: DesignSystemCardRole = .card, isSelected: Bool = false) -> some View {
        modifier(DesignSystemCardModifier(role: role, isSelected: isSelected))
    }

    func designSystemAmount(_ font: Font = .largeTitle.bold()) -> some View {
        modifier(DesignSystemAmountModifier(font: font))
    }

    func designSystemSecondaryButton() -> some View {
        buttonStyle(DesignSystemSecondaryButtonStyle())
    }

    #if os(macOS)
    func designSystemSidebarBackground(_ scheme: ColorScheme) -> some View {
        scrollContentBackground(.hidden)
            .background(DesignSystemColors.card(scheme))
    }
    #endif

    @ViewBuilder
    func designSystemDecimalKeyboard() -> some View {
        #if os(iOS) || os(visionOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
