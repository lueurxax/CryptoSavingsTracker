import Foundation

@MainActor
enum RevolutLinkedAssetGuard {
    static func requireDisconnected(
        _ assets: [Asset],
        localConnection: @MainActor () throws -> UUID? = { try RevolutAssetBalanceFlow.localManagementAssetID() }
    ) throws {
        guard !assets.isEmpty else { return }
        if !assets.contains(where: \.isRevolutBacked) {
            guard let linkedID = try localConnection(), assets.contains(where: { $0.id == linkedID }) else { return }
        }
        throw PersistenceMutationError.validationFailed(
            "Open Edit Asset and disconnect the Revolut account before changing or deleting this asset."
        )
    }
}
