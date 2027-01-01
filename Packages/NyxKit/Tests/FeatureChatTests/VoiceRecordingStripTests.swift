import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Observation
import SwiftUI
import Testing
import UIKit
import ViewInspector
import os

@testable import FeatureChat

/// The strip that stands in the composer's field while a voice note records
/// (`docs/protocols/attachments.md`, "On the device"): held, locked, cancelled and sent, what it
/// shows and what is left of it after. nyx-android's desktop `WindowRecording`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct VoiceRecordingStripTests {
  let fixture = ChatFixture()
  private let recording = StateValue<VoiceRecordingState>(.idle)

  init() {
    let recording = recording
    fixture.observeVoiceRecording.stub(answer: { recording.observe() })
  }

  /// A chat with a recording under way, its mic held.
  private func held() async -> ChatViewModel {
    let vm = await fixture.directViewModel(open: 1)
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))
    return vm
  }

  private func sample(_ vm: ChatViewModel, elapsedMs: Int64, level: Float = 1) async {
    recording.value = .recording(elapsedMs: elapsedMs, level: level)
    #expect(await waitUntil { vm.voiceMeter.reading.elapsedMs == elapsedMs })
  }

  // MARK: Held

  @Test("held: the strip has the recording from its start, with the cue to slide and no bin")
  func heldShowsTheRecording() async {
    let vm = await held()
    #expect(vm.state.isRecordingVoice)
    #expect(vm.state.voiceCapture == .held)

    await sample(vm, elapsedMs: 50)
    await sample(vm, elapsedMs: 100, level: 0.25)

    #expect(vm.voiceMeter.reading.levels == [255, 127])
    let strip = VoiceRecordingIndicator(meter: vm.voiceMeter, locked: false, onDiscard: {})
    #expect(strip.showsSlideCue)
    #expect(!strip.showsBin)
    #expect(strip.lockedValue == "")
  }

  @Test("a sample of the recorder changes nothing the chat's screen reads")
  func samplesDoNotRedrawTheScreen() async {
    let vm = await held()
    await sample(vm, elapsedMs: 50)
    let changed = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = vm.state
    } onChange: {
      changed.withLock { $0 = true }
    }

    await sample(vm, elapsedMs: 100)
    await sample(vm, elapsedMs: 150)

    #expect(!changed.withLock { $0 })
  }

  @Test("the meter keeps as many levels as the widest waveform draws")
  func levelsAreCapped() {
    let meter = VoiceMeter()
    for step in 1...(VoiceMeter.levelBars + 3) {
      meter.add(elapsedMs: Int64(step), level: step > VoiceMeter.levelBars ? 1 : 0)
    }

    #expect(meter.reading.levels.count == VoiceMeter.levelBars)
    #expect(meter.reading.levels.suffix(4) == [0, 255, 255, 255])
  }

  @Test(
    "the waveform draws as many bars as fit, none where not one does",
    arguments: [
      (0.0, 0), (5.0, 0), (60.0, 10), (10_000.0, 128),
    ])
  func barsThatFit(pitches: Double, expected: Int) {
    // Widths in points before the UI scale, six to a bar
    #expect(VoiceLiveWaveform.bars(width: .ui(pitches)) == expected)
  }

  // MARK: Locked

  @Test("locked: the strip goes on with the bin, without the cue, and says it is locked")
  func lockedGoesOn() async {
    let vm = await held()
    await sample(vm, elapsedMs: 50)

    vm.onVoiceRecordLocked()
    #expect(await settle(vm, open: 1))
    await sample(vm, elapsedMs: 100)

    #expect(vm.state.isRecordingVoice)
    #expect(vm.state.voiceCapture == .locked)
    #expect(vm.voiceMeter.reading.levels.count == 2)
    let strip = VoiceRecordingIndicator(meter: vm.voiceMeter, locked: true, onDiscard: {})
    #expect(!strip.showsSlideCue)
    #expect(strip.showsBin)
    #expect(strip.lockedValue == L10n.string(.attachmentVoiceLocked))
  }

  // MARK: Cancelled and sent

  @Test("cancelled: the strip goes and nothing of the recording is left")
  func cancelledLeavesNothing() async {
    let vm = await held()
    await sample(vm, elapsedMs: 50)

    vm.onVoiceRecordCancelled()
    #expect(await settle(vm, open: 1))

    #expect(!vm.state.isRecordingVoice)
    #expect(vm.state.voiceCapture == .idle)
    #expect(vm.voiceMeter.reading == VoiceMeter.Reading())
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(fixture.discardVoiceRecording.callCount == 1)
  }

  @Test("sent: the strip goes, nothing of the recording is left, and the note leaves")
  func sentLeavesNothing() async {
    let draft = ChatViewModelVoiceNotesTests.draft()
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    let vm = await held()
    vm.onVoiceRecordLocked()
    await sample(vm, elapsedMs: 1_000)

    vm.onVoiceRecordSent()
    #expect(await settle(vm, open: 1))

    #expect(!vm.state.isRecordingVoice)
    #expect(vm.state.voiceCapture == .idle)
    #expect(vm.voiceMeter.reading == VoiceMeter.Reading())
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(fixture.sendAttachments.calls.count == 1)
  }

  // MARK: In the composer

  @Test("the strip stands in the field from the start of the hold, and goes with the recording")
  func stripStandsInTheField() async throws {
    let composer = try Composer()
    #expect(composer.fieldAlpha == 1)

    composer.model.state.isRecordingVoice = true
    composer.model.state.voiceCapture = .held

    #expect(await waitUntil { composer.fieldAlpha == 0 })

    composer.model.state.isRecordingVoice = false
    composer.model.state.voiceCapture = .idle

    #expect(await waitUntil { composer.fieldAlpha == 1 })
  }

  @Test("the keyboard stays up under the strip, and types nothing into the hidden field")
  func keyboardStaysUp() async throws {
    let composer = try Composer()
    let field = composer.field
    #expect(field.becomeFirstResponder())

    composer.model.state.isRecordingVoice = true
    composer.model.state.voiceCapture = .locked
    #expect(await waitUntil { composer.fieldAlpha == 0 })

    #expect(field.window != nil)
    #expect(field.isFirstResponder)
    #expect(!composer.takes("a"))

    composer.model.state.isRecordingVoice = false
    composer.model.state.voiceCapture = .idle
    #expect(await waitUntil { composer.fieldAlpha == 1 })

    #expect(field.isFirstResponder)
    #expect(composer.takes("a"))
  }

  @Test("locked in the composer: the strip's bin cancels the recording")
  func binCancels() throws {
    let composer = try Composer()
    composer.model.state.isRecordingVoice = true
    composer.model.state.voiceCapture = .locked
    let label = L10n.string(.attachmentVoiceRecordCancel)

    try Probe(model: composer.model).inspect()
      .find(ViewType.Button.self) { try $0.accessibilityLabel().string() == label }
      .tap()

    #expect(composer.model.cancels == 1)
  }

  @Observable
  @MainActor
  final class Model {
    var state = ChatUiState()
    var cancels = 0
  }

  private struct Probe: View {
    let model: Model
    @FocusState private var isFocused: Bool

    var body: some View {
      ChatComposer(
        state: model.state, isFocused: $isFocused,
        actions: ChatComposerActions(
          onCancelReply: {}, onCancelEdit: {}, onDismissLinkPreview: {}, onAttachClick: {},
          onRemoveAttachment: { _ in }, onSendAsFileChange: { _, _ in }, onViewOnceChange: { _ in },
          onRemoveVoiceNote: {},
          onVoiceDraftPlay: {}, onVoiceDraftSeek: { _ in }, onVoiceSpeedCycle: {},
          onVoicePress: {}, onVoiceRelease: {}, onVoiceCancel: { model.cancels += 1 },
          onVoiceLock: {}, onVoiceSend: {}, onAllowMicrophone: {},
          onImagePaste: { _ in }, onPickMention: { _ in }),
        voiceMeter: VoiceMeter(), microphoneRefusal: nil, onMessageChange: { _ in }, onSend: {},
        onScheduleSend: {}
      )
      .nyxTheme()
      .frame(maxHeight: .infinity, alignment: .bottom)
    }
  }

  /// A composer on screen, over a state the test changes.
  @MainActor
  private struct Composer {
    let model = Model()
    let field: UITextView
    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))

    init() throws {
      model.state.conversation = ChatFixture.testConversation()
      let controller = UIHostingController(rootView: Probe(model: model))
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.view.layoutIfNeeded()
      field = try #require(Self.textView(in: controller.view))
    }

    /// How solid the field is drawn, through every view it stands in.
    var fieldAlpha: CGFloat {
      window.layoutIfNeeded()
      return sequence(first: field as UIView, next: \.superview).reduce(1) { $0 * $1.alpha }
    }

    /// Whether the field would take `text` typed into it.
    func takes(_ text: String) -> Bool {
      field.delegate?.textView?(
        field, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: text) ?? true
    }

    private static func textView(in view: UIView) -> UITextView? {
      if let found = view as? UITextView { return found }
      return view.subviews.lazy.compactMap { textView(in: $0) }.first
    }
  }
}
