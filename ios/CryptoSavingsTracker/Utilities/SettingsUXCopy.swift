//
//  SettingsUXCopy.swift
//  CryptoSavingsTracker
//

import Foundation

enum SettingsUXCopy {
    static let syncSectionFooter =
        "Sync keeps your latest savings data up to date, while local storage only supports cached helper data."

    static func navigationHint(destination: String) -> String {
        "Double tap to open \(destination)."
    }
}
