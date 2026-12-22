import Testing

@testable import NyxDomain
@testable import NyxProtocol

/// `UpdateNotice`: what the app shows while the mediator no longer takes this build's messages.
/// The update screen is full-screen until the user dismisses it to read; the composer stays off
/// for as long as the mediator asks for a newer build, whatever the screen shows.
struct UpdateNoticeTests {
  private let asked = UpdateRequired(minClient: 50)

  @Test("nothing shows and nothing is held before the mediator asks for an update")
  func quietByDefault() {
    let notice = UpdateNotice()

    #expect(!notice.showsFullScreen)
    #expect(!notice.holdsSending)
  }

  @Test("an update asked for shows the full screen and holds sending")
  func askedForShowsTheFullScreen() {
    var notice = UpdateNotice()

    notice.apply(asked)

    #expect(notice.showsFullScreen)
    #expect(!notice.isReadOnly)
    #expect(notice.holdsSending)
    #expect(notice.required == asked)
  }

  @Test("an update asked for by a NACK alone, with no build named, shows it as well")
  func askedWithNoBuild() {
    var notice = UpdateNotice()

    notice.apply(UpdateRequired(minClient: nil))

    #expect(notice.showsFullScreen)
    #expect(notice.holdsSending)
  }

  @Test("dismissing the screen leaves the app readable with sending still held")
  func dismissalIsReadOnly() {
    var notice = UpdateNotice()
    notice.apply(asked)

    notice.dismissFullScreen()

    #expect(!notice.showsFullScreen)
    #expect(notice.isReadOnly)
    #expect(notice.holdsSending)
  }

  @Test(
    "the mediator asking again, for the same build or a newer one, does not bring the screen back")
  func askingAgainKeepsItDismissed() {
    var notice = UpdateNotice()
    notice.apply(asked)
    notice.dismissFullScreen()

    notice.apply(asked)
    notice.apply(UpdateRequired(minClient: 60))

    #expect(!notice.showsFullScreen)
    #expect(notice.holdsSending)
  }

  @Test("the mediator no longer asking ends the hold, and a later ask shows the screen again")
  func clearedThenRaisedAgain() {
    var notice = UpdateNotice()
    notice.apply(asked)
    notice.dismissFullScreen()

    notice.apply(nil)

    #expect(!notice.showsFullScreen)
    #expect(!notice.isReadOnly)
    #expect(!notice.holdsSending)
    #expect(notice.required == nil)

    notice.apply(asked)

    #expect(notice.showsFullScreen)
    #expect(notice.holdsSending)
  }

  @Test("dismissing with no update asked for changes nothing, and the next ask still shows")
  func dismissingNothing() {
    var notice = UpdateNotice()

    notice.dismissFullScreen()
    notice.apply(asked)

    #expect(notice.showsFullScreen)
  }
}
