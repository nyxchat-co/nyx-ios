import Foundation
import NyxDomain
import Testing
import UserNotifications
import os

@testable import NyxL10n
@testable import NyxPushCore

/// Pins what the extension hands the system: the push's content with the texts of the kinds in
/// the body, a mark of the kinds it shows and of those the push state does not hold, which the
/// next wake reads back, everything else as it came, delivered once; and, at the end of the time
/// budget, the neutral "New message" in the app's language, marked as not recorded.
@Suite(.timeLimit(.minutes(1)))
struct WakeDeliveryTests {
  private let texts: WakeTexts

  init() throws {
    let defaults = try #require(UserDefaults(suiteName: "NyxPushCoreTests.\(UUID().uuidString)"))
    let localizer = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })
    localizer.preferredLanguage = .english
    texts = WakeTexts(localizer: localizer)
  }

  /// The content of a wake as the mediator sends it (plan S11.3).
  private func pushed() -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.body = "New message"
    content.title = "Sent title"
    content.subtitle = "Sent subtitle"
    content.sound = .default
    content.userInfo = ["v": "1", "p": WakePayloadTests.chat]
    return content
  }

  @Test("should show the kinds' texts in the body and nothing in the title")
  func kindsContent() {
    let content = WakeContent.content(
      for: .kinds([.whistle, .chat]), from: pushed(), texts: texts)

    #expect(content.body == "New message")
    #expect(content.title.isEmpty)
    #expect(content.subtitle.isEmpty)
    #expect(content.sound != nil)
    #expect(content.userInfo["v"] as? String == "1")
    #expect(content.userInfo["p"] as? String == WakePayloadTests.chat)
    #expect(content.userInfo[WakeContent.kindsKey] as? [String] == ["CHAT", "WHISTLE"])
    #expect(content.userInfo[WakeContent.unrecordedKey] as? [String] == [])
  }

  @Test("should show Call ended without a sound and passively, Missed call as sent")
  func callEndedIsQuiet() {
    let ended = WakeContent.content(for: .kinds([.callEnded]), from: pushed(), texts: texts)
    let missed = WakeContent.content(for: .kinds([.missedCall]), from: pushed(), texts: texts)

    #expect(ended.body == "Call ended")
    #expect(ended.sound == nil)
    #expect(ended.interruptionLevel == .passive)
    #expect(missed.body == "Missed call")
    #expect(missed.sound != nil)
    #expect(missed.interruptionLevel == .active)
  }

  @Test("should not show a whistle on the lock screen, only in the kinds the app reads back")
  func whistleLooksLikeAChat() {
    let whistle = WakeContent.content(for: .kinds([.whistle]), from: pushed(), texts: texts)
    let chat = WakeContent.content(for: .kinds([.chat]), from: pushed(), texts: texts)
    let both = WakeContent.content(
      for: .kinds([.chat, .whistle, .connection]), from: pushed(), texts: texts)

    #expect(whistle.body == chat.body)
    #expect(whistle.title == chat.title)
    #expect(whistle.subtitle == chat.subtitle)
    #expect(both.body == "New message · New connection")
    // The kind is only in the userInfo, which no screen shows
    #expect(whistle.userInfo[WakeContent.kindsKey] as? [String] == ["WHISTLE"])
    #expect(WakeContent.alert(of: whistle) == .kinds([.whistle]))
    #expect(!whistle.body.localizedCaseInsensitiveContains("whistle"))
  }

  @Test("should read back the alert it delivered, with the kinds the state does not hold")
  func readBack() {
    let alerts: [WakeAlert] = [
      .kinds([.chat, .whistle]),
      .kinds([.whistle, .chat, .message], unrecorded: [.message, .chat]),
      .neutralUnrecorded,
    ]

    let read = alerts.map {
      WakeContent.alert(of: WakeContent.content(for: $0, from: pushed(), texts: texts))
    }

    #expect(
      read == [
        .kinds([.chat, .whistle]),
        .kinds([.chat, .whistle, .message], unrecorded: [.chat, .message]),
        .neutralUnrecorded,
      ])
    let content = WakeContent.content(
      for: .kinds([.whistle, .message], unrecorded: [.message, .connection]), from: pushed(),
      texts: texts)
    #expect(content.userInfo[WakeContent.unrecordedKey] as? [String] == ["MESSAGE"])
  }

  @Test(
    "should mark the kinds that waited on screen before the wake, and keep the mark",
    arguments: [(2.0, []), (7.9, []), (8.0, ["CHAT"]), (3_600.0, ["CHAT"])])
  func older(age: TimeInterval, marked: [String]) {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let first = WakeContent.content(for: .kinds([.chat]), from: pushed(), texts: texts)

    let second = WakeContent.content(
      for: .kinds([.chat, .connection]), from: pushed(), texts: texts,
      older: WakeContent.older(
        in: first, deliveredAt: now.addingTimeInterval(-age), now: now))

    #expect(second.userInfo[WakeContent.olderKey] as? [String] == marked)
    // The next wake comes a second later
    let kept = WakeContent.older(in: second, deliveredAt: now, now: now.addingTimeInterval(1))
    #expect(kept.map(\.rawValue) == marked)
  }

  @Test("should deliver a push that is not a wake as it was sent")
  func asSent() {
    let original = pushed()

    let content = WakeContent.content(for: .asSent, from: original, texts: texts)

    #expect(content === original)
    #expect(!WakeContent.isWakeAlert(content))
  }

  @Test("should tell its own wake alerts from anything else")
  func marks() {
    let delivered = WakeContent.content(for: .neutral, from: pushed(), texts: texts)
    let local = UNMutableNotificationContent()
    local.body = "New message"

    #expect(WakeContent.isWakeAlert(delivered))
    #expect(WakeContent.alert(of: delivered) == .neutral)
    #expect(!WakeContent.isWakeAlert(pushed()))
    #expect(!WakeContent.isWakeAlert(local))
  }

  @Test("should deliver once, whichever comes second")
  func once() {
    let recorder = DeliveryRecorder()
    let delivery = WakeDelivery(content: pushed(), texts: texts, contentHandler: recorder.record)

    delivery.deliver(.kinds([.chat]))
    delivery.expire()
    delivery.deliver(.kinds([.whistle]))

    #expect(recorder.bodies == ["New message"])
  }

  @Test("should deliver New message when the time runs out first")
  func expiry() {
    let recorder = DeliveryRecorder()
    let delivery = WakeDelivery(content: pushed(), texts: texts, contentHandler: recorder.record)

    delivery.expire()
    delivery.deliver(.kinds([.chat]))

    #expect(recorder.bodies == ["New message"])
    #expect(recorder.alerts == [.neutralUnrecorded])
  }

  @Test("should deliver once when the handler and the expiry race")
  func race() {
    for _ in 0..<50 {
      let recorder = DeliveryRecorder()
      let delivery = WakeDelivery(content: pushed(), texts: texts, contentHandler: recorder.record)

      DispatchQueue.concurrentPerform(iterations: 8) { index in
        if index.isMultiple(of: 2) {
          delivery.expire()
        } else {
          delivery.deliver(.kinds([.chat]))
        }
      }

      #expect(recorder.bodies.count == 1)
    }
  }
}

/// Records what a content handler is handed, from any thread.
private final class DeliveryRecorder: Sendable {
  private let delivered = OSAllocatedUnfairLock(initialState: [(String, WakeAlert?)]())

  var bodies: [String] { delivered.withLock { $0.map(\.0) } }

  /// What each content delivered shows, as the next wake reads it back.
  var alerts: [WakeAlert?] { delivered.withLock { $0.map(\.1) } }

  func record(_ content: UNNotificationContent) {
    let entry = (content.body, WakeContent.alert(of: content))
    delivered.withLock { $0.append(entry) }
  }
}
