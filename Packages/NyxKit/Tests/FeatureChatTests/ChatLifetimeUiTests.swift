import NyxDesignSystem
import NyxL10n
import NyxProtocol
import SwiftUI
import Testing

@testable import FeatureChat

/// The words of the timer sheet's choices and of a view-once placeholder: nyx-android's
/// `ChatTimerSheet` and `ViewOnceBubble`.
@MainActor
@Suite
struct ChatLifetimeUiTests {
  @Test("the sheet words off as Off and every other choice as its duration")
  func timerLabels() {
    #expect(ChatTimerSheet.label(0) == L10n.string(.chatTimerOptionOff))
    for secs in ChatTimerCodec.choices where secs != 0 {
      #expect(ChatTimerSheet.label(secs) == ChatTimerSheet.duration(secs))
    }
  }

  @Test("the sheet offers Off first and a duration for each of the other choices")
  func timerChoices() {
    #expect(ChatTimerCodec.choices.first == 0)
    #expect(ChatTimerCodec.choices.count > 1)
    #expect(
      ChatTimerCodec.choices.allSatisfy {
        $0 == 0 || ($0 >= ChatTimerCodec.minSecs && $0 <= ChatTimerCodec.maxSecs)
      })
  }

  @Test("each stage of a view-once placeholder has words of its own")
  func viewOnceLabels() {
    let labels = [ViewOnceStage.toOpen, .opened, .sent].map { ViewOnceBubble<EmptyView>.label($0) }

    #expect(labels[0] == L10n.string(.viewOnceToOpen))
    #expect(labels[1] == L10n.string(.viewOnceOpened))
    #expect(labels[2] == L10n.string(.viewOnceSent))
    #expect(Set(labels).count == 3)
  }

  @Test("an opened view-once placeholder has an open eye and the others a closed one")
  func viewOnceIcons() {
    #expect(ViewOnceBubble<EmptyView>.icon(.toOpen) == .eyeOff)
    #expect(ViewOnceBubble<EmptyView>.icon(.sent) == .eyeOff)
    #expect(ViewOnceBubble<EmptyView>.icon(.opened) == .eye)
  }
}
