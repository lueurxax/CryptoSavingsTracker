#if canImport(UIKit)
import CloudKit
import UIKit

@MainActor
final class FamilyShareAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = connectingSceneSession.configuration
        configuration.delegateClass = FamilyShareSceneDelegateBridge.self
        return configuration
    }
}

@MainActor
final class FamilyShareSceneDelegateBridge: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard connectionOptions.cloudKitShareMetadata != nil,
              BootstrapLaunchContext.current().runsProductionFeatures else { return }
        DIContainer.shared.familyShareAcceptanceCoordinator.acceptPendingInvitation(from: connectionOptions)
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        guard BootstrapLaunchContext.current().runsProductionFeatures else { return }
        DIContainer.shared.familyShareAcceptanceCoordinator.acceptInvitation(metadata)
    }
}
#elseif os(macOS)
import AppKit
import CloudKit

@MainActor
final class FamilyShareAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        guard BootstrapLaunchContext.current().runsProductionFeatures else { return }
        DIContainer.shared.familyShareAcceptanceCoordinator.acceptInvitation(metadata)
    }
}
#endif
