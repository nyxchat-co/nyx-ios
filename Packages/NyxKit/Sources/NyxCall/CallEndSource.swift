import CallKit
import os

/// What a call the system says has ended was ended by. CallKit's end action carries no source, and
/// it is the same whether the person declined, ended this call to answer another one, or used a
/// headset, a car or a watch.
public enum CallSystemEndSource: Sendable, Equatable {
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
