import FeatureContacts
import UIKit

/// A camera that records what a controller asks of it and hands in the codes a test gives it: the
/// Scan code tab's and the transfer screen's camera.
@MainActor
public final class FakeQrCodeCamera: QrCodeCamera {
  public var isAuthorized: Bool
  /// What the system answers a request for the camera.
  public var accessAnswer: Bool
  public private(set) var requestCount = 0
  public private(set) var startCount = 0
  public private(set) var stopCount = 0
  /// The `onCode` of the last `start(onCode:)`, which a test calls as the camera would.
  public private(set) var onCode: (@MainActor (String) -> Void)?

  public init(isAuthorized: Bool = true, accessAnswer: Bool = true) {
    self.isAuthorized = isAuthorized
    self.accessAnswer = accessAnswer
  }

  public func requestAccess() async -> Bool {
    requestCount += 1
    isAuthorized = accessAnswer
    return accessAnswer
  }

  public func start(onCode: @escaping @MainActor (String) -> Void) {
    startCount += 1
    self.onCode = onCode
  }

  public func stop() {
    stopCount += 1
  }

  public func makePreviewView() -> UIView {
    UIView()
  }
}
