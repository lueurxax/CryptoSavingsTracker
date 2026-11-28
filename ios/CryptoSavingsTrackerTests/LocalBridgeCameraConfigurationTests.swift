import Foundation
import Testing

#if os(iOS)
struct LocalBridgeCameraConfigurationTests {
    @Test("iOS declares why the QR pairing scanner requests camera access")
    func cameraPermissionIncludesPairingPurpose() {
        let purpose = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String
        #expect(purpose?.localizedCaseInsensitiveContains("pair") == true)
    }
}
#endif
