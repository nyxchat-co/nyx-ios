import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import FeatureChat

/// The send button stays level with the field's last line when a long draft grows the field.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ComposerSendSlotLayoutTests {
  private struct Frames {
    let field: CGRect
    let send: CGRect
  }

  private struct Probe: View {
    let state: ChatUiState
    let onSendSlotFrame: (CGRect) -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
      ChatComposer(
        state: state, isFocused: $isFocused,
        actions: ChatComposerActions(
          onCancelReply: {}, onCancelEdit: {}, onDismissLinkPreview: {}, onAttachClick: {},
          onRemoveAttachment: { _ in }, onSendAsFileChange: { _, _ in }, onViewOnceChange: { _ in },
          onRemoveVoiceNote: {},
          onVoiceDraftPlay: {}, onVoiceDraftSeek: { _ in }, onVoiceSpeedCycle: {},
          onVoicePress: {}, onVoiceRelease: {}, onVoiceCancel: {},
          onVoiceLock: {}, onVoiceSend: {}, onAllowMicrophone: {},
          onImagePaste: { _ in }, onPickMention: { _ in }),
        microphoneRefusal: nil, onMessageChange: { _ in }, onSend: {}, onScheduleSend: {},
        onSendSlotFrame: onSendSlotFrame
      )
      .nyxTheme()
      .frame(maxHeight: .infinity, alignment: .bottom)
    }
  }

  private static func frames(draft: String) -> Frames {
    var state = ChatUiState()
    state.conversation = ChatFixture.testConversation()
    state.messageInput = draft
    var slot = CGRect.zero
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let controller = UIHostingController(
      rootView: Probe(state: state, onSendSlotFrame: { slot = $0 }))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    for _ in 0..<8 {
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    defer { window.isHidden = true }
    let field = textView(in: controller.view)!
    return Frames(
      field: field.convert(field.bounds, to: nil),
      send: slot)
  }

  private static func textView(in view: UIView) -> UITextView? {
    if let found = view as? UITextView { return found }
    return view.subviews.lazy.compactMap { textView(in: $0) }.first
  }

  @Test("the send button keeps the field's bottom edge as the draft grows to many lines")
  func sendStaysAtTheBottom() throws {
    let one = Self.frames(draft: "hello")
    let many = Self.frames(draft: "a\nb\nc\nd\ne\nf")

    #expect(many.field.height > one.field.height + 40)
    // The field pads 12 points (before the UI scale) under its text, so the button's bottom sits
    // that far below it
    #expect(abs((many.send.maxY - many.field.maxY) - .ui(12)) < 1)
    #expect(many.send.minY > many.field.midY)
    // One line looks as it did: the button is centred on the field
    #expect(abs(one.send.midY - one.field.midY) < 1)
  }
}
