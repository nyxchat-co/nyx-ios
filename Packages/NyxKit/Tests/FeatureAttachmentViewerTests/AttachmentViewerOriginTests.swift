import Testing

@testable import FeatureAttachmentViewer

/// The viewer offers "Show in chat" only where the chat is not already the screen below it.
@MainActor
struct AttachmentViewerOriginTests {
  @Test(
    "should offer Show in chat only for a viewer opened from outside the chat",
    arguments: [(AttachmentViewerOrigin.chat, false), (.gallery, true)])
  func showInChat(origin: AttachmentViewerOrigin, offered: Bool) {
    #expect(origin.offersShowInChat == offered)
  }

  @Test("should keep the origin the call site gave the view model")
  func viewModelKeepsOrigin() {
    let fixture = AttachmentViewerFixture()
    for origin in AttachmentViewerOrigin.allCases {
      #expect(fixture.makeViewModel(origin: origin).origin == origin)
    }
  }
}
