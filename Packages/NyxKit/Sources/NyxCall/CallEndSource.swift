import AVFoundation
import CallKit
import WatchConnectivity
import os

/// Who ended a call the system says has ended. CallKit's end action carries no source, and it is
/// the same whether the person declined, ended this call to answer another one, or used a headset,
/// a car or a watch.
public enum CallSystemEndSource: Sendable, Equatable {
  /// Surely the person, on this phone's own screen or buttons.
  case person
  /// The person or an accessory: nothing tells them apart.
  case unattributed
  /// Taken as not the person: another call was seen while the ring was on, and the system ends
  /// this one to answer that one with the same action as a Decline.
  case system
}

/// A call the phone has, Nyx's own included.
public struct PhoneCall: Sendable, Equatable {
  public let uuid: UUID
  public let hasEnded: Bool

  public init(uuid: UUID, hasEnded: Bool) {
    self.uuid = uuid
    self.hasEnded = hasEnded
  }
}

/// The phone's calls, as the system tells them.
public protocol PhoneCalls: Sendable {
  /// The calls the phone has now. It can still be empty in a process that has just started.
  var current: [PhoneCall] { get }
  /// Tells `onChange` every change of a call from here on.
  func observe(_ onChange: @escaping @Sendable (PhoneCall) -> Void)
}

/// `PhoneCalls` over CallKit's observer.
final class ObservedCalls: NSObject, PhoneCalls, CXCallObserverDelegate, @unchecked Sendable {
  private let observer: CXCallObserver
  private let onChange = OSAllocatedUnfairLock<(@Sendable (PhoneCall) -> Void)?>(initialState: nil)

  init(_ observer: CXCallObserver) {
    self.observer = observer
  }

  var current: [PhoneCall] { observer.calls.map(Self.call) }

  func observe(_ onChange: @escaping @Sendable (PhoneCall) -> Void) {
    self.onChange.withLock { $0 = onChange }
    // The main queue, the provider delegate's: what the system says in turn is heard in turn
    observer.setDelegate(self, queue: nil)
  }

  func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
    onChange.withLock { $0 }?(Self.call(call))
  }

  private static func call(_ call: CXCall) -> PhoneCall {
    PhoneCall(uuid: call.uuid, hasEnded: call.hasEnded)
  }
}

/// What is known of a system call as its end action arrives.
struct CallEndFacts: Equatable {
  /// A call that is not Nyx's was on the phone at some time since this ring was reported.
  var otherCallSeen: Bool
  /// How long ago this ring was reported, nil for a call this process did not report.
  var ringAgeMs: Int64?
  /// Where the phone plays.
  var outputs: [AVAudioSession.Port]
  var watchMayBePaired: Bool

  /// Sooner than this after its ring begins, an end is not surely the person's: it declines as a
  /// hang-up does, and dismisses nothing.
  static let personDeclinesAfterMs: Int64 = 2_000

  var source: CallSystemEndSource {
    if otherCallSeen { return .system }
    guard let ringAgeMs, ringAgeMs >= Self.personDeclinesAfterMs else { return .unattributed }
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
