/// A recorded voice note the user has not sent yet (`docs/protocols/attachments.md`, "On the
/// device"), as the composer holds it.
///
/// It is already encrypted into this device's attachment store, under a fresh key that the data
/// layer keeps in memory inside this object and that nothing here exposes. Sending it hands the
/// file and the key to the message; `discard()` deletes the file and zeroes the key, and the app
/// lock does the same to every draft not sent. A draft lives no longer than the process and the
/// session: nothing on disk names its file, so after a process death the attachment sweep at the
/// first PIN of the next process deletes it.
public protocol VoiceNoteDraft: AnyObject, Sendable {
  /// How long it is: 1 to 1 800 000 ms.
  var durationMs: Int64 { get }

  /// 1 to 100 amplitude bytes, for the composer's preview; a copy.
  var waveform: [UInt8] { get }

  /// The `padded_size` its blob has: what a receiver's `max_bytes` is held against.
  var paddedSize: Int64 { get }

  /// The id the playback layer opens this draft's player by, in the place of an item's id: it is
  /// random, naming the draft and nothing of its file or key, and stops resolving once the draft
  /// is sent or discarded.
  var playbackId: String { get }

  /// Deletes the file and zeroes the key. Does nothing once the draft was sent or discarded.
  func discard()
}

/// What starting a voice note's recording came to (`docs/protocols/attachments.md`, "On the
/// device"). The raw value is the Kotlin name.
public enum VoiceRecordingStart: String, Sendable, Hashable, CaseIterable {
  case started = "STARTED"

  /// A recording is running already: there is never more than one.
  case busy = "BUSY"

  /// No microphone permission, or the microphone did not open or start (another app may hold it).
  case noMicrophone = "NO_MICROPHONE"

  /// The encoder or the recording's file did not start.
  case noEncoder = "NO_ENCODER"
}

/// Where the voice-note recording is.
public enum VoiceRecordingState: Sendable, Hashable {
  /// Nothing is being recorded.
  case idle

  /// Recording, `elapsedMs` so far; `level` is the loudness of the last moment, 0 to 1.
  case recording(elapsedMs: Int64, level: Float = 0)

  /// Paused after `elapsedMs`: nothing is heard or kept until it resumes.
  case paused(elapsedMs: Int64)

  /// Stopped by itself after `elapsedMs`, at the 30-minute limit or because the microphone failed;
  /// stopping it hands the note over as usual.
  case ended(elapsedMs: Int64)
}

/// What stopping a recording came to.
///
/// Its description names the case, and the draft by its own description only.
public enum VoiceRecordingResult: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// The note is encrypted and held as `draft`, to be sent or discarded.
  case recorded(draft: any VoiceNoteDraft)

  /// No draft: nothing was kept.
  case failed(reason: VoiceRecordingFailure)

  public var description: String {
    switch self {
    case .recorded(let draft): "Recorded(\(String(describing: draft)))"
    case .failed(let reason): "Failed(reason=\(reason.rawValue))"
    }
  }

  public var debugDescription: String { description }
}

/// Why a recording left no draft. The raw value is the Kotlin name.
public enum VoiceRecordingFailure: String, Sendable, Hashable, CaseIterable {
  /// No recording was running.
  case notRecording = "NOT_RECORDING"

  /// Shorter than `VoiceRecordingLimits.minDurationMs`: a tap rather than a hold.
  case tooShort = "TOO_SHORT"

  /// The note could not be finalised, checked or encrypted: "Couldn't prepare this item".
  case notPrepared = "NOT_PREPARED"

  /// The app locked meanwhile; the lock screen covers it.
  case locked = "LOCKED"
}

/// How long a voice note may be.
public enum VoiceRecordingLimits {
  /// A shorter recording is taken for a tap on the mic and kept as nothing.
  public static let minDurationMs: Int64 = 1_000

  /// 30 minutes; the recording stops by itself there.
  public static let maxDurationMs: Int64 = 1_800_000
}
