/// The composer's voice-note recording (`docs/protocols/attachments.md`, "On the device"): one
/// recording at a time, from the microphone into a file that has no clock time and no metadata,
/// finalised and encrypted into a draft as soon as it stops.
///
/// `start()`, `stop()` and `discard()` take effect in the order they are called. The app lock ends
/// a recording under way and discards every draft without going through here.
public protocol VoiceRecordingRepository: Sendable {
  /// Idle, recording with the time so far, paused, or ended by itself and waiting for `stop()`.
  ///
  /// Hot: each access returns a new stream that starts with the current state and then yields
  /// every change, until the caller stops iterating.
  var state: AsyncStream<VoiceRecordingState> { get }

  /// Opens the microphone and starts recording. Needs the microphone permission.
  func start() async throws -> VoiceRecordingStart

  /// Stops the recording, or takes the one that ended by itself, and turns it into a draft: the
  /// note is finalised, checked and encrypted at once, and its plaintext deleted. A recording
  /// shorter than `VoiceRecordingLimits.minDurationMs` is deleted instead.
  func stop() async throws -> VoiceRecordingResult

  /// Pauses the recording under way, or resumes a paused one into the same note; the time paused
  /// is not counted.
  func setPaused(_ paused: Bool) async throws

  /// Ends the recording under way, if any, and deletes it. Not async, so a holder that goes away
  /// (a dismissed screen) can call it; a `start()` called after it waits for it.
  func discard()
}
