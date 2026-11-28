//
//  DashboardAccessibilityCopy.swift
//  CryptoSavingsTracker
//

enum DashboardAccessibilityCopy {
    static func transactionRecoveryTitle(hasAssets: Bool) -> String {
        hasAssets ? "Choose an Asset First" : "Add an Asset First"
    }

    static func transactionRecoveryMessage(goalName: String, hasAssets: Bool) -> String {
        if hasAssets {
            return "Pick the asset you want to use for \(goalName) before logging this transaction."
        }

        return "Add an asset to \(goalName) before logging a transaction so the contribution has somewhere to go."
    }

    static func transactionRecoveryPrimaryActionHint(hasAssets: Bool) -> String {
        if hasAssets {
            return "Double tap to choose the asset you want to use before recording this transaction."
        }

        return "Double tap to add an asset for this goal before recording a transaction."
    }

    static func transactionRecoveryDismissHint(hasAssets: Bool) -> String {
        if hasAssets {
            return "Double tap to close this message and continue reviewing the dashboard until you are ready to choose an asset."
        }

        return "Double tap to close this message and continue reviewing the dashboard until you are ready to add an asset."
    }

    static func transactionRecoveryFooter(hasAssets: Bool) -> String {
        if hasAssets {
            return "You can come back after linking the right asset."
        }

        return "You can come back after linking an asset to this goal."
    }

    static func assetSelectionLabel(currency: String, address: String?) -> String {
        guard let address, !address.isEmpty else {
            return "\(currency) asset"
        }
        return "\(currency) asset, address \(address)"
    }

    static func assetSelectionHint(currency: String) -> String {
        "Double tap to continue with the \(currency) asset."
    }

    static let assetPickerDismissHint = "Double tap to close asset selection and return to the dashboard."
}
