import NyxDomain
import Observation

/// What the in-app camera captures: a photo, or a video when the conversation takes one.
/// nyx-android's `CameraMode`; the raw value is the Kotlin name.
public enum CameraMode: String, Sendable, Hashable, CaseIterable {
  case photo = "PHOTO"
  case video = "VIDEO"
}

/// Where the in-app camera's video recording is (`docs/protocols/attachments.md`, "On the device").
public enum VideoRecordingState: Sendable, Hashable {
  /// Nothing records: the record control starts a recording.
  case idle
  /// The file is being made and the recorder started; the record control waits.
  case starting
  /// Recording, `elapsedMs` in; the record control stops it.
  case recording(elapsedMs: Int64)
  /// A stop was asked, by the control or the length limit, and the recorder is finishing the
  /// file.
  case stopping(elapsedMs: Int64)
}

/// What the screen does with the recorder after an event.
public enum RecorderCommand: String, Sendable, Hashable, CaseIterable {
  case start = "START"
  case stop = "STOP"
  case none = "NONE"
}

/// How one recording ended, for the screen to hand on.
public enum RecordingEnd: Sendable, Hashable {
  /// A usable recording under `sourceUri`: it joins the selection.
  case recorded(sourceUri: String)
  /// The recorder failed: what it left under `sourceUri`, if anything, is deleted, and the screen
  /// says so.
  case failed(sourceUri: String?)
  /// The screen went while it recorded: what it left under `sourceUri` is deleted, and nothing is
  /// said.
  case abandoned(sourceUri: String)
}

/// The in-app camera's video recording as a state machine (`docs/protocols/attachments.md`, "On the
/// device"; the attachments protocol, the video row), apart from AVFoundation so that it is tested
/// on its own: nyx-android's `VideoRecordingController`. `VideoRecordingState.idle` → `.starting`
/// (the record control; a file is made for it) → `.recording` (the recorder started; its progress
/// moves the elapsed time) → `.stopping` (the control again, or `limitMs` reached) → `.idle` once
/// the recorder has finished the file, with the `RecordingEnd` the screen hands on.
///
/// The recording stops at `limitMs`, `recordingLimitMs` by default, so a clip the camera made is
/// never one the preparer refuses as too long. A recording that is running when the screen goes
/// (`onLeave()`) is stopped and, once finished, abandoned (`RecordingEnd.abandoned`), so its file
/// is deleted. One running when the screen goes only because the activity is recreated for a
/// configuration change (`onConfigurationChange()`) is stopped and, once finished, recorded
/// (`RecordingEnd.recorded`), so it joins the selection as a stop would have it; iOS recreates no
/// screen for a rotation, a fold or a resize, so nothing on iOS calls it, and a recording simply
/// goes on across them. The state is observable, so the controls follow it.
@MainActor
@Observable
public final class VideoRecordingController {
  /// The camera stops this far short of `MediaLimits.maxVideoDurationMs`: the file's length as a
  /// player reads it runs a frame or an audio packet past what the recorder counted, and the
  /// preparer refuses anything over the limit. `STOP_MARGIN_MS`.
  public static let stopMarginMs: Int64 = 1_000

  /// Where the camera stops a recording: 14:59. `RECORDING_LIMIT_MS`.
  public static let recordingLimitMs: Int64 = MediaLimits.maxVideoDurationMs - stopMarginMs

  public let limitMs: Int64

  public private(set) var state: VideoRecordingState = .idle

  /// The last recording failed; cleared when the next one starts.
  public private(set) var failed = false

  @ObservationIgnored private var sourceUri: String?
  @ObservationIgnored private var leaving = false
  @ObservationIgnored private var keepOnLeave = false

  public init(limitMs: Int64 = VideoRecordingController.recordingLimitMs) {
    self.limitMs = limitMs
  }

  /// Whether a recording is under way: the mode switch, the flip and the close-as-cancel follow
  /// it.
  public var isActive: Bool { state != .idle }

  /// The record control: from `.idle` it starts, while recording it stops, and otherwise it waits.
  public func onRecordClick() -> RecorderCommand {
    switch state {
    case .idle:
      if leaving { return .none }
      failed = false
      state = .starting
      return .start
    case .recording(let elapsedMs):
      state = .stopping(elapsedMs: elapsedMs)
      return .stop
    case .starting, .stopping:
      return .none
    }
  }

  /// The file for the recording that is `.starting`, by its source URI, or nil when none could be
  /// made (then it failed). Whether the recorder should start: false too when the screen went
  /// meanwhile, and the file is the caller's to delete then.
  public func onTarget(_ sourceUri: String?) -> Bool {
    guard state == .starting else { return false }
    guard let sourceUri else {
      _ = fail()
      return false
    }
    if leaving {
      state = .idle
      return false
    }
    self.sourceUri = sourceUri
    return true
  }

  /// The recorder started writing.
  public func onStarted() {
    if state == .starting { state = .recording(elapsedMs: 0) }
  }

  /// The recorder has `recordedMs` of video. Returns whether it must stop now, because the
  /// recording reached `limitMs`: the state is `.stopping` then.
  public func onProgress(_ recordedMs: Int64) -> Bool {
    let elapsed = min(max(recordedMs, 0), limitMs)
    switch state {
    case .starting, .recording:
      if recordedMs >= limitMs {
        state = .stopping(elapsedMs: elapsed)
        return true
      }
      state = .recording(elapsedMs: elapsed)
      return false
    case .stopping(let elapsedMs):
      state = .stopping(elapsedMs: max(elapsedMs, elapsed))
      return false
    case .idle:
      return false
    }
  }

  /// The recorder finished the file, `usable` or not (a stop, the limit, the camera going away in
  /// the background are usable; an encoder or a storage failure is not). Nil when nothing was
  /// recording.
  public func onFinalized(usable: Bool) -> RecordingEnd? {
    if state == .idle { return nil }
    let uri = sourceUri
    sourceUri = nil
    if leaving && !keepOnLeave, let uri {
      state = .idle
      return .abandoned(sourceUri: uri)
    }
    if usable, let uri {
      state = .idle
      return .recorded(sourceUri: uri)
    }
    return fail(uri)
  }

  /// The recorder refused to start: what it left is deleted and the screen says so, unless the
  /// screen went meanwhile.
  public func onStartFailed() -> RecordingEnd? {
    onFinalized(usable: false)
  }

  /// The screen goes: a recording under way is stopped, and abandoned once finished.
  public func onLeave() -> RecorderCommand {
    leaving = true
    if case .recording(let elapsedMs) = state {
      state = .stopping(elapsedMs: elapsedMs)
      return .stop
    }
    return .none
  }

  /// The screen goes because the activity is recreated for a configuration change: a recording
  /// under way is stopped, and kept once finished when the file is usable, rather than abandoned.
  public func onConfigurationChange() -> RecorderCommand {
    keepOnLeave = true
    return onLeave()
  }

  private func fail(_ uri: String? = nil) -> RecordingEnd {
    state = .idle
    failed = !leaving
    if leaving, let uri { return .abandoned(sourceUri: uri) }
    return .failed(sourceUri: uri)
  }
}
