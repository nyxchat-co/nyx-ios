import NyxTestSupport
import Observation
import SwiftUI
import Testing
import UIKit

@testable import FeatureChat

/// What a message row's wrappers do to the state of the bubble inside them: opening or closing the
/// search, and each step from match to match, change what a row's swipe and its VoiceOver value
/// say, and must not make SwiftUI treat the bubble as a new view (an `if` between two chains of
/// modifiers does), which would reset every bubble on screen: a voice note's player, a tile's
/// download, a link preview.
@MainActor
@Observable
private final class RowProbe {
  var swipeEnabled = true
  var isCurrentMatch = false
  /// How often the bubble came on screen and went off it.
  @ObservationIgnored var appeared = 0
  @ObservationIgnored var disappeared = 0
  /// What each evaluation of the host's body was given.
  @ObservationIgnored var renders: [(swipe: Bool, current: Bool)] = []
}

private struct RowHost: View {
  let probe: RowProbe

  var body: some View {
    let _ = probe.renders.append((probe.swipeEnabled, probe.isCurrentMatch))
    Text("a bubble")
      .onAppear { probe.appeared += 1 }
      .onDisappear { probe.disappeared += 1 }
      .swipeToReply(SwipeToReplyConfiguration(enabled: probe.swipeEnabled, onReply: {}))
      .currentMatchSemantics(isCurrent: probe.isCurrentMatch)
  }
}

/// What a tile under a selectable row reads from its environment.
@MainActor
@Observable
private final class TileProbe {
  var selecting = false
  @ObservationIgnored var select: AttachmentSelect?
  @ObservationIgnored var isSelecting: Bool?
  @ObservationIgnored var started: [String?] = []

  func read(_ select: AttachmentSelect?, _ selecting: Bool) {
    self.select = select
    isSelecting = selecting
  }
}

private struct TileStandIn: View {
  let probe: TileProbe
  @Environment(\.selectAttachment) private var selectAttachment
  @Environment(\.isSelectingMessages) private var isSelectingMessages

  var body: some View {
    let _ = probe.read(selectAttachment, isSelectingMessages)
    Text("a tile")
  }
}

private struct SelectableHost: View {
  let probe: TileProbe

  var body: some View {
    let start = { @MainActor @Sendable [probe] (attachmentId: String?) in
      probe.started.append(attachmentId)
    }
    SelectableMessage(
      selecting: probe.selecting, selected: false, onStart: start, onToggle: {},
      content: { TileStandIn(probe: probe) })
  }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RowIdentityTests {
  private static let size = CGSize(width: 390, height: 200)

  /// The bubble on screen in a window, once.
  private func show(_ probe: RowProbe) async -> (UIWindow, UIHostingController<RowHost>) {
    let host = UIHostingController(rootView: RowHost(probe: probe))
    let window = UIWindow(frame: CGRect(origin: .zero, size: Self.size))
    window.rootViewController = host
    window.makeKeyAndVisible()
    #expect(await waitUntil { probe.appeared == 1 })
    return (window, host)
  }

  /// Takes the window off the screen, so a later test does not find it key.
  private static func close(_ window: UIWindow) {
    window.isHidden = true
    window.rootViewController = nil
  }

  /// Runs `change` on the probe, waits until the host has drawn with it, and lets the layout that
  /// would bring a new bubble on screen run.
  private func apply(
    _ probe: RowProbe, _ host: UIViewController, _ change: () -> Void
  ) async {
    let before = probe.renders.count
    change()
    #expect(await waitUntil { probe.renders.count > before })
    for _ in 0..<10 {
      host.view.layoutIfNeeded()
      await Task.yield()
    }
  }

  @Test("the bubble keeps its state when the swipe to reply turns off and on")
  func swipeToggleKeepsTheBubble() async {
    let probe = RowProbe()
    let (window, host) = await show(probe)
    defer { Self.close(window) }

    // The search opens: no reply can be sent
    await apply(probe, host) { probe.swipeEnabled = false }
    // And closes again
    await apply(probe, host) { probe.swipeEnabled = true }

    #expect(probe.appeared == 1)
    #expect(probe.disappeared == 0)
  }

  @Test("the bubble keeps its state when it becomes the current search match and stops being it")
  func currentMatchKeepsTheBubble() async {
    let probe = RowProbe()
    let (window, host) = await show(probe)
    defer { Self.close(window) }

    await apply(probe, host) { probe.isCurrentMatch = true }
    await apply(probe, host) { probe.isCurrentMatch = false }

    #expect(probe.appeared == 1)
    #expect(probe.disappeared == 0)
  }

  @Test("a tile in a selectable row selects its message with its item, also while picking")
  func aTileReachesTheSelection() async throws {
    let probe = TileProbe()
    let window = UIWindow(frame: CGRect(origin: .zero, size: Self.size))
    window.rootViewController = UIHostingController(rootView: SelectableHost(probe: probe))
    window.makeKeyAndVisible()
    defer { Self.close(window) }
    #expect(await waitUntil { probe.isSelecting == false })

    let select = try #require(probe.select)
    select(ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice))
    #expect(probe.started == [ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice).id])

    probe.selecting = true
    #expect(await waitUntil { probe.isSelecting == true })
    #expect(probe.select != nil)
  }
}
