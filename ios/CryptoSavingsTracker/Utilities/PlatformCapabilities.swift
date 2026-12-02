//
//  PlatformCapabilities.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI
import Combine

// MARK: - Platform Capabilities Protocol

/// Defines platform-specific capabilities and behaviors
protocol PlatformCapabilities {
    /// Minimum touch target size for accessibility
    var minTouchTargetSize: CGFloat { get }
    
    /// Navigation style preference
    var navigationStyle: NavigationStylePreference { get }
    var inlineNavigationBar: Bool { get }
}

// MARK: - Supporting Types

enum NavigationStylePreference {
    case stack          // iPhone-style navigation
    case splitView      // iPad/macOS-style navigation
    case tabs           // Tab-based navigation
}

// MARK: - Platform Implementations

#if os(iOS)
struct iOSCapabilities: PlatformCapabilities {
    var minTouchTargetSize: CGFloat { 44 }
    var navigationStyle: NavigationStylePreference {
        UIDevice.current.userInterfaceIdiom == .pad ? .splitView : .stack
    }
    var inlineNavigationBar: Bool { true }
}
#endif

#if os(macOS)
struct macOSCapabilities: PlatformCapabilities {
    var minTouchTargetSize: CGFloat { 32 }
    var navigationStyle: NavigationStylePreference { .splitView }
    var inlineNavigationBar: Bool { false }
}
#endif

#if os(visionOS)
struct visionOSCapabilities: PlatformCapabilities {
    var minTouchTargetSize: CGFloat { 48 }
    var navigationStyle: NavigationStylePreference { .splitView }
    var inlineNavigationBar: Bool { false }
}
#endif

// MARK: - Platform Manager

/// Centralized manager for platform-specific behavior
@MainActor
class PlatformManager: ObservableObject {
    static let shared = PlatformManager()
    
    private init() {}
    
    /// Current platform capabilities
    var capabilities: PlatformCapabilities {
        #if os(iOS)
        return iOSCapabilities()
        #elseif os(macOS)
        return macOSCapabilities()
        #elseif os(visionOS)
        return visionOSCapabilities()
        #else
        return iOSCapabilities() // Fallback
        #endif
    }

    /// Get minimum touch target modifier
    func minTouchTarget() -> some ViewModifier {
        return MinTouchTargetModifier(minSize: capabilities.minTouchTargetSize)
    }
}

// MARK: - Custom Modifiers

struct MinTouchTargetModifier: ViewModifier {
    let minSize: CGFloat
    
    func body(content: Content) -> some View {
        content
            .frame(minWidth: minSize, minHeight: minSize)
    }
}

// MARK: - SwiftUI Environment Extensions

private struct PlatformCapabilitiesKey: EnvironmentKey {
    static let defaultValue: PlatformCapabilities = {
        #if os(iOS)
        return iOSCapabilities()
        #elseif os(macOS)
        return macOSCapabilities()
        #elseif os(visionOS)
        return visionOSCapabilities()
        #else
        return iOSCapabilities()
        #endif
    }()
}

extension EnvironmentValues {
    var platformCapabilities: PlatformCapabilities {
        get { self[PlatformCapabilitiesKey.self] }
        set { self[PlatformCapabilitiesKey.self] = newValue }
    }
}

// MARK: - Convenience View Extensions

extension View {
    /// Apply platform-appropriate minimum touch target size
    func platformTouchTarget() -> some View {
        let platform = PlatformManager.shared
        return self.modifier(platform.minTouchTarget())
    }
}

struct InlineNavBarModifier: ViewModifier {
    @Environment(\.platformCapabilities) private var platform

    func body(content: Content) -> some View {
        #if os(iOS)
        if platform.inlineNavigationBar {
            content.navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
