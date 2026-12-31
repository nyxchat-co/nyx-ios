import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing
import ViewInspector

@testable import NyxAppCore

/// The offer of Standard on screen: what the sheet says and offers for each kind of offer, and what
/// its buttons do.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StandardOfferViewTests {
  private let clock = TestClock()

  private struct Row {
    let name: String
    let offer: StandardOffer
    let texts: [L10nKey]
    let buttons: [L10nKey]
  }

  private static let rows = [
    Row(
      name: "Medium on the main device", offer: StandardOffer(level: .tor, linked: false),
      texts: [.torOfferBody, .torOfferSwitchBody],
      buttons: [.torOfferWait, .torOfferSwitch, .torBannerAction]),
    Row(
      name: "Medium on a linked device", offer: StandardOffer(level: .tor, linked: true),
      texts: [.torOfferBody, .torOfferMainDevice],
      buttons: [.torOfferWait, .torBannerAction]),
    Row(
      name: "Maximum", offer: StandardOffer(level: .maximum, linked: false),
      texts: [.torOfferBody],
      buttons: [.torOfferWait, .torOfferPrivacySettings]),
  ]

  @Test("each offer has its words and buttons, and each button does its own")
  func sheet() throws {
    for row in Self.rows {
      let taps = Recorder<L10nKey>()
      let sheet = StandardOfferSheet(
        offer: row.offer, onKeepWaiting: { taps.append(.torOfferWait) },
        onSwitch: { taps.append(.torOfferSwitch) },
        onOpenSettings: { taps.append(StandardOfferSheet.settingsKey(row.offer)) })
      let tree = try sheet.inspect()

      #expect(StandardOfferSheet.paragraphs(row.offer) == row.texts, "\(row.name)")
      for key in [L10nKey.torOfferTitle] + row.texts {
        _ = try tree.find(text: L10n.string(key))
      }
      for key in row.buttons { try tree.find(button: L10n.string(key)).tap() }
      #expect(taps.values == row.buttons, "\(row.name)")
      if !row.buttons.contains(.torOfferSwitch) {
        #expect(throws: (any Error).self, "\(row.name)") {
          try tree.find(button: L10n.string(.torOfferSwitch))
        }
      }
    }
  }

  @Test("the switch hides the offer, runs once and says what it did not do")
  func switching() async {
    let offer = StandardOffer(level: .tor, linked: false)
    let calls = Recorder<String>()
    let reports = Recorder<L10nKey>()
    let (offers, continuation) = AsyncStream.makeStream(of: StandardOffer?.self)
    let (release, released) = AsyncStream.makeStream(of: Void.self)
    let model = StandardOfferViewModel(
      observeOffer: { offers }, keepWaiting: {},
      switchToStandard: {
        await MainActor.run { calls.append("switch") }
        for await _ in release { break }
        return .notSaved
      },
      openSettings: {}, report: { reports.append($0) }, clock: clock)
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    continuation.yield(offer)
    #expect(await waitUntil { model.offer == offer })

    model.onShown()
    clock.advance(by: .seconds(1))
    model.onSwitchToStandard()
    model.onSwitchToStandard()
    #expect(model.offer == nil)

    released.yield()
    #expect(await waitUntil { !reports.values.isEmpty })
    #expect(calls.values == ["switch"])
    #expect(reports.values == [.torForAllNotSaved])
  }

  @Test("waiting and the settings both wait, and only the settings open them")
  func waiting() {
    let calls = Recorder<String>()
    let model = StandardOfferViewModel(
      observeOffer: { AsyncStream { _ in } },
      keepWaiting: { [calls] in MainActor.assumeIsolated { calls.append("wait") } },
      switchToStandard: { nil }, openSettings: { calls.append("settings") }, report: { _ in },
      clock: clock)
    model.onShown()
    clock.advance(by: .seconds(1))

    model.onKeepWaiting()
    model.onOpenSettings()

    #expect(calls.values == ["wait", "wait", "settings"])
  }

  @Test("for a second after it appears, again and again, the sheet takes no tap")
  func deadTime() async {
    let calls = Recorder<String>()
    let model = StandardOfferViewModel(
      observeOffer: { AsyncStream { _ in } },
      keepWaiting: { [calls] in MainActor.assumeIsolated { calls.append("wait") } },
      switchToStandard: {
        await MainActor.run { calls.append("switch") }
        return nil
      },
      openSettings: { calls.append("settings") }, report: { _ in }, clock: clock)
    func tapAll() {
      model.onKeepWaiting()
      model.onSwitchToStandard()
      model.onOpenSettings()
    }

    // Not on screen yet, then in its first second
    tapAll()
    model.onShown()
    tapAll()
    clock.advance(by: .milliseconds(999))
    tapAll()
    #expect(calls.values == [])

    clock.advance(by: .milliseconds(1))
    model.onKeepWaiting()
    #expect(calls.values == ["wait"])

    // It comes back, after the network did: a second of nothing again
    clock.advance(by: .seconds(60))
    model.onShown()
    tapAll()
    #expect(calls.values == ["wait"])
    clock.advance(by: .seconds(1))
    model.onSwitchToStandard()
    #expect(await waitUntil { calls.values == ["wait", "switch"] })
  }

  @Test("the sheet says when it appears")
  func appears() throws {
    let shown = Recorder<String>()
    let sheet = StandardOfferSheet(
      offer: StandardOffer(level: .tor, linked: false), onShown: { shown.append("shown") },
      onKeepWaiting: {}, onSwitch: {}, onOpenSettings: {})

    // The first view down the tree that has something to do on appearing is the sheet itself
    _ = try sheet.inspect().find(where: { (try? $0.callOnAppear()) != nil })

    #expect(shown.values == ["shown"])
  }
}
