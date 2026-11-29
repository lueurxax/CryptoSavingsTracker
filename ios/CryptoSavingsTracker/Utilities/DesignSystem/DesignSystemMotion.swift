import SwiftUI

enum DesignSystemMotion {
    static func transition(reduceMotion: Bool, duration: Double = 0.3) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }
}
