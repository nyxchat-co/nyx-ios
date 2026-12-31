import AVFoundation
import WatchConnectivity

/// Who ended a call the system says has ended. CallKit's end action carries no source, and it is
/// the same whether the person declined, ended this call to answer another one, or used a headset,
/// a car or a watch.
public enum CallSystemEndSource: Sendable, Equatable {
  /// Surely the person, on this phone's own screen or buttons.
  case person
  /// The person or an accessory: nothing tells them apart.
  case unattributed
  /// Taken as not the person: another call was on, or the ring had only just begun.
  case system
}

/// What is known of a system call as its end action arrives.
struct CallEndFacts: Equatable {
  /// Another call was on the phone as this one was reported, or is now.
  var otherCallOn: Bool
  /// How long ago this ring was reported, nil for a call this process did not report.
  var ringAgeMs: Int64?
  /// Where the phone plays.
  var outputs: [AVAudioSession.Port]
  var watchMayBePaired: Bool

  /// Sooner than this after its ring begins, an end is not the person's: nobody has read the screen
  /// and reached for Decline.
  static let personDeclinesAfterMs: Int64 = 2_000

  var source: CallSystemEndSource {
    if otherCallOn { return .system }
    guard let ringAgeMs else { return .unattributed }
    if ringAgeMs < Self.personDeclinesAfterMs { return .system }
    let builtIn: [AVAudioSession.Port] = [.builtInReceiver, .builtInSpeaker]
    guard !watchMayBePaired, !outputs.isEmpty, outputs.allSatisfy(builtIn.contains) else {
      return .unattributed
    }
    return .person
  }
}

/// Whether a watch may be paired, which can end a call from the wrist. True until the system has
/// said otherwise; a device that takes no watch has none.
public final class PairedWatch: NSObject, WCSessionDelegate, Sendable {
  private let supported = WCSession.isSupported()

  public override init() {
    super.init()
    guard supported else { return }
    WCSession.default.delegate = self
    WCSession.default.activate()
  }

  public var mayBePaired: Bool {
    guard supported else { return false }
    let session = WCSession.default
    return session.activationState != .activated || session.isPaired
  }

  public func session(
    _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
    error: (any Error)?
  ) {}

  public func sessionDidBecomeInactive(_ session: WCSession) {}

  public func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
