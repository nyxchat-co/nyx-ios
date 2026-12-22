import NyxTestSupport
import Testing

@testable import NyxTor

extension TorControllerTests {
  @Test(
    "a failed status is logged once, by its reason's number",
    arguments: [
      ("offline", 1), ("blocked", 2), ("no_onion_hosts", 3), ("invalid_bridge_line", 4),
      ("pt_start_failed", 5), ("client_init", 0),
    ])
  func failedStatusIsLogged(code: String, reason: Int) {
    let recorder = DiagRecorder()
    let hub = TorStatusHub()

    hub.set(.failed(code: code))
    hub.set(.failed(code: code))

    #expect(recorder.values(of: .torFail) == [[reason]])
  }
}
