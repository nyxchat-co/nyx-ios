import LocalAuthentication
import Testing

@testable import NyxDesignSystem

/// The brand name each `LABiometryType` shows in the biometric texts, and no name for a device
/// without a sensor, which keeps the generic Android text.
struct DeviceBiometryTests {
  @Test(
    "should name the device's biometry as Apple does",
    arguments: [
      (LABiometryType.faceID, "Face ID" as String?),
      (.touchID, "Touch ID"),
      (.opticID, "Optic ID"),
      (.none, nil),
    ] as [(LABiometryType, String?)])
  func name(type: LABiometryType, expected: String?) {
    #expect(DeviceBiometry(type)?.name == expected)
  }
}
