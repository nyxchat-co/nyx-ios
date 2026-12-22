import Foundation
import NyxL10n
import NyxLogicTestSupport
import Testing

@testable import NyxShareCore

@Suite
struct ShareHandoffTests {
  private let center = RecordingHandoffCenter()
  private let inbox: ShareInbox
  private let scratch = TemporaryFolder("ShareHandoffTests")

  init() {
    inbox = ShareInbox(baseDirectory: scratch.url.appending(path: "base"))
  }

  @Test(
    "a staged share stays whole and is announced by one generic notification that names nothing of it"
  )
  func announcesGenerically() async throws {
    try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
    let file = scratch.url.appending(path: "secret-holiday.png")
    try Data("png".utf8).write(to: file)
    #expect(
      try inbox.stage(
        text: "private words",
        files: [
          .init(file: file, route: .media, name: "secret-holiday.png", mediaType: "image/png")
        ]
      ))

    await ShareHandoff(center: center).announce()

    #expect(try #require(inbox.claim()).items.count == 1)
    let posted = center.posted
    #expect(posted.count == 1)
    #expect(posted[0].identifier == ShareHandoff.identifier)
    #expect(posted[0].category == ShareHandoff.categoryIdentifier)
    #expect(!posted[0].body.isEmpty)
    for revealed in ["secret", "holiday", "png", "private", "words"] {
      #expect(!posted[0].body.localizedStandardContains(revealed), "\(revealed)")
    }
  }

  @Test(
    "the extension points at the notification only when notifications may show",
    arguments: [(true, L10nKey.shareExtensionTapNotification), (false, .shareExtensionOpenNyx)])
  func stagedMessage(allowed: Bool, message: L10nKey) {
    #expect(ShareHandoff.stagedMessage(notificationsAllowed: allowed) == message)
  }

  @Test("the link that opens the app carries nothing of the share")
  func appLinkIsFixed() {
    #expect(ShareHandoff.appLink.absoluteString == "https://invite.nyxchat.co/i#share")
  }

  @Test("a second share replaces the first notification, so one waits at most")
  func oneNotificationAtMost() async {
    let handoff = ShareHandoff(center: center)

    await handoff.announce()
    await handoff.announce()

    #expect(center.waiting == [ShareHandoff.identifier])
  }

  @Test("withdrawing takes the waiting notification back, and a second withdraw is harmless")
  func withdrawn() async {
    let handoff = ShareHandoff(center: center)
    await handoff.announce()

    handoff.withdraw()
    handoff.withdraw()

    #expect(center.waiting.isEmpty)
  }
}

private final class RecordingHandoffCenter: ShareHandoffCenter, @unchecked Sendable {
  struct Posted: Equatable {
    let identifier: String
    let category: String
    let body: String
  }

  private let lock = NSLock()
  private var all: [Posted] = []
  private var kept: [String] = []

  var posted: [Posted] { lock.withLock { all } }
  var waiting: [String] { lock.withLock { kept } }

  func post(identifier: String, category: String, body: String) async {
    lock.withLock {
      all.append(Posted(identifier: identifier, category: category, body: body))
      kept.removeAll { $0 == identifier }
      kept.append(identifier)
    }
  }

  func withdraw(identifier: String) {
    lock.withLock { kept.removeAll { $0 == identifier } }
  }

  func allowsNotifications() async -> Bool { true }
}
