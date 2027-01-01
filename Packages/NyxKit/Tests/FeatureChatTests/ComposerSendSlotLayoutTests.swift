import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import FeatureChat

/// The send button stays level with the field's last line as it grows, the "+" stands as far from
/// the text as from the edge, and the field takes no caption for a view-once photo.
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
    var direction = LayoutDirection.leftToRight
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
        voiceMeter: VoiceMeter(), microphoneRefusal: nil, onMessageChange: { _ in }, onSend: {},
        onScheduleSend: {},
        onSendSlotFrame: onSendSlotFrame
      )
      .nyxTheme()
      .frame(maxHeight: .infinity, alignment: .bottom)
      .environment(\.layoutDirection, direction)
    }
  }

  private static func frames(draft: String) -> Frames {
    var state = ChatUiState()
    state.conversation = ChatFixture.testConversation()
    state.messageInput = draft
    var slot = CGRect.zero
    let field = shown(
      state, onSendSlotFrame: { slot = $0 }, read: { $0.convert($0.bounds, to: nil) })
    return Frames(field: field, send: slot)
  }

  /// What `read` finds in the field of a composer on screen with `state`.
  private static func shown<Value>(
    _ state: ChatUiState, direction: LayoutDirection = .leftToRight,
    onSendSlotFrame: @escaping (CGRect) -> Void = { _ in },
    read: (UITextView) -> Value
  ) -> Value {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let controller = UIHostingController(
      rootView: Probe(state: state, onSendSlotFrame: onSendSlotFrame, direction: direction))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    for _ in 0..<8 {
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    defer { window.isHidden = true }
    return read(textView(in: controller.view)!)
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

  @Test(
    "the + stands as far from the text as from the edge of the field",
    arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func attachGapsAreEqual(direction: LayoutDirection) {
    /// How far the text field starts from the edge of the screen the row starts at.
    func textStart(withAttach: Bool) -> CGFloat {
      var state = ChatUiState()
      state.conversation = ChatFixture.testConversation()
      // An edit has no "+"
      if !withAttach { state.editing = EditingMessage(messageId: "message", original: "old") }
      let field = Self.shown(state, direction: direction) { $0.convert($0.bounds, to: nil) }
      return direction == .leftToRight ? field.minX : 390 - field.maxX
    }

    // Without the "+" the text stands `paddingMedium` inside the field, which gives its edge
    let edge = textStart(withAttach: false) - NyxDimensions.paddingMedium
    // The glyph sits in the middle of its button, which starts where it puts the glyph
    // `composerAttachInset` from the edge
    let glyphEnd = edge + NyxDimensions.composerAttachInset + NyxDimensions.iconSizeMedium

    #expect(
      abs(textStart(withAttach: true) - glyphEnd - NyxDimensions.composerAttachInset) < 0.5)
  }

  @Test("the field takes no caption while view once is on, but lets go of a text and of an edit")
  func viewOnceTakesNoCaption() {
    var state = ChatUiState()
    state.conversation = ChatFixture.testConversation()
    #expect(Self.shown(state) { $0.isEditable })

    state.viewOnce = true
    #expect(!Self.shown(state) { $0.isEditable })

    state.messageInput = "shared"
    #expect(Self.shown(state) { $0.isEditable }, "a text in the way can be taken out")

    state.messageInput = ""
    state.editing = EditingMessage(messageId: "message", original: "old")
    #expect(Self.shown(state) { $0.isEditable }, "an edit is a text of its own")
  }
}
