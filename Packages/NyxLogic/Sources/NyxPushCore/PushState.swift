import NyxDomain

/// A wake type a registration asks for (`docs/protocols/push.md`, "Registration"). The port of
/// nyx-android's `PushWakeType`.
public enum PushWakeType: String, Sendable, Hashable, CaseIterable {
  /// Message wakes: "New message" (a chat and a whistle both show it), "New connection".
  case message

  /// The name `push-register` sends.
  public var wire: String { rawValue }

  /// The wake type named `wire`, or nil for a name this app does not know.
  public static func fromWire(_ wire: String) -> PushWakeType? {
    allCases.first { Array($0.wire.utf8) == Array(wire.utf8) }
  }
}

/// A ring this phone was woken for, by the id its wake carries, and when the mark was made.
public struct RingMark: Sendable, Hashable, Codable {
  /// How long a mark is kept (epoch milliseconds), at least as long as a ring can still be
  /// replayed by the provider.
  public static let keptMs: Int64 = 120_000
  private static let capacity = 8

  public var id: String
  public var atMs: Int64

  public init(id: String, atMs: Int64) {
    self.id = id
    self.atMs = atMs
  }

  /// `marks` without the ones past `keptMs`, with `id` added at `now`, newest eight at most.
  public static func adding(_ id: String, to marks: [RingMark], now: Int64) -> [RingMark] {
    let kept = marks.filter { now - $0.atMs < keptMs && $0.id != id }
    return Array((kept + [RingMark(id: id, atMs: now)]).suffix(capacity))
  }
}

/// What the mediator may hold as this install's `apns-voip` registration.
public struct VoipRegistration: Sendable, Hashable, Codable {
  /// The slot of the device push key it carries; nil when the state file held no record of it.
  public var key: DevicePushKeySlot?

  /// The PushKit token of the last ACKed one, as hex; nil while none was.
  public var token: String?

  /// The epoch day it was sent.
  public var day: Int64?

  public init(key: DevicePushKeySlot? = nil, token: String? = nil, day: Int64? = nil) {
    self.key = key
    self.token = token
    self.day = day
  }
}

/// The push state of `docs/protocols/push.md`, kept by `PushStateStore`: the port of
/// nyx-android's `PushState`, with `apnsContacted` for Firebase's `firebaseContacted` and with the
/// kinds the wake alert still shows (plan O3).
public struct PushState: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// The APNs device token this install last received, as hex, or nil.
  public var token: String?

  /// Something may have registered this install with APNs: set before every call that can, as
  /// Android's `firebaseContacted` is, and cleared once the install is unregistered, so a level
  /// without push and logging out contact Apple only when there may be something to
  /// delete there. Set before the call, it also covers a registration a cancelled or failed token
  /// fetch left pending with the system, which `isRegisteredForRemoteNotifications` does not show
  /// yet.
  public var apnsContacted: Bool

  /// A registration is owed to the mediator: a new token, a wake that opened under neither device
  /// push key, push coming back at a level change, or an attempt that was not ACKed.
  public var pendingRegister: Bool

  /// How many times `pendingRegister` has been asked for, so an ACK clears it only when no new
  /// request came in while its frame was out. A Kotlin `Int`, so it wraps at `Int32.max` as it
  /// does on Android.
  public var registerRequests: Int32

  /// `push-unregister "*"` is owed to the mediator, since the privacy level lost push. Never set
  /// together with `pendingRegister`: the later action clears the other.
  public var pendingUnregister: Bool

  /// The epoch day of the last ACKed registration, or nil when the mediator holds none, or may
  /// have taken it off without its answer coming through.
  public var registeredDay: Int64?

  /// The wake types of that registration.
  public var registeredWakes: Set<PushWakeType>

  /// The slot of the device push key that registration carried.
  public var currentKey: DevicePushKeySlot?

  /// The `apns-voip` registration beside it, or nil when the mediator holds none.
  public var voip: VoipRegistration?

  /// The mediator may hold that registration with `dismiss: true` (`docs/protocols/push.md`,
  /// "Registration"): set before such a frame goes out, so a raise of the level knows to take it
  /// back.
  public var dismissHeld: Bool

  /// A logout could not finish dropping this install's registration, so the mediator may still
  /// wake this install for the account that logged out. The next sync finishes it before anything
  /// else, whatever the level says, and registers nothing until it is done; until then every wake
  /// is that account's, shows only the neutral "New message" and writes nothing.
  public var pendingLogoutCleanUp: Bool

  /// The kinds the last wake alert the extension recorded shows (plan O3). Every wake alert has the
  /// collapse id `m`, so each replaces the one before; the extension sets this to the kinds of each
  /// wake and those of the alert on screen that still show, and shows them all. The app takes a
  /// kind out when the user opens the list that shows it, so the next alert drops it.
  public var kindsShown: Set<NotificationKind>

  /// While the clock is before this (epoch milliseconds), every chat that can wake this phone is
  /// muted for a time, so a message wake shows without a sound or a banner; 0 when one of them is
  /// not. The app writes it while it is open, since the extension cannot open the database.
  public var quietUntilMs: Int64

  /// The local id of the one visible direct chat that can wake this phone, when there is exactly one
  /// (never a group's id, which its members share, nor a hidden chat's): a tap on its wake alert opens it. Nil otherwise.
  public var soleChat: String?

  /// The rings a cancel wake ended, written by the extension. The app reads it when a Darwin
  /// notification tells it, and when a VoIP push for a listed ring arrives, which it ends at once.
  public var cancelledRings: [RingMark]

  /// The rings the app already ended itself, whatever way, written by the app. A cancel for one
  /// of them shows "Call ended" without a sound, not "Missed call".
  public var finishedRings: [RingMark]

  public init(
    token: String? = nil,
    apnsContacted: Bool = false,
    pendingRegister: Bool = false,
    registerRequests: Int32 = 0,
    pendingUnregister: Bool = false,
    registeredDay: Int64? = nil,
    registeredWakes: Set<PushWakeType> = [],
    currentKey: DevicePushKeySlot? = nil,
    voip: VoipRegistration? = nil,
    pendingLogoutCleanUp: Bool = false,
    kindsShown: Set<NotificationKind> = [],
    quietUntilMs: Int64 = 0,
    soleChat: String? = nil,
    cancelledRings: [RingMark] = [],
    finishedRings: [RingMark] = [],
    dismissHeld: Bool = false
  ) {
    self.token = token
    self.apnsContacted = apnsContacted
    self.pendingRegister = pendingRegister
    self.registerRequests = registerRequests
    self.pendingUnregister = pendingUnregister
    self.registeredDay = registeredDay
    self.registeredWakes = registeredWakes
    self.currentKey = currentKey
    self.voip = voip
    self.pendingLogoutCleanUp = pendingLogoutCleanUp
    self.kindsShown = kindsShown
    self.quietUntilMs = quietUntilMs
    self.soleChat = soleChat
    self.cancelledRings = cancelledRings
    self.finishedRings = finishedRings
    self.dismissHeld = dismissHeld
  }

  /// What a logout leaves when it could not finish dropping the registration: the defaults for
  /// whoever signs in next, with that clean-up owed and APNs counted as contacted, as on Android.
  public static let loggedOutCleanUpOwed = PushState(
    apnsContacted: true, pendingLogoutCleanUp: true)

  /// What a state that cannot be read stands for: `push-unregister "*"` owed. It fails closed: an
  /// install whose state was lost unregisters, and registers again where the level has push.
  public static let unreadable = PushState(apnsContacted: true, pendingUnregister: true)

  /// Whether this state belongs to an install that was registered or meant to be: it holds a
  /// token, a registration or a device push key. A fresh install and one whose data a duress PIN
  /// erased hold the defaults, so they are told apart by holding none of the
  /// three.
  public var holdsInstall: Bool { token != nil || registeredDay != nil || currentKey != nil }

  /// Whether a wake may show its kinds under this state: not one whose registration is being
  /// withdrawn, not the logged-out account's, and not an erased or never registered install's.
  public var showsWakes: Bool { !pendingUnregister && !pendingLogoutCleanUp && holdsInstall }

  /// This state with a registration asked for: pending-register set, counted, and
  /// pending-unregister cleared.
  public func requestingRegister() -> PushState {
    var state = self
    state.pendingRegister = true
    state.pendingUnregister = false
    state.registerRequests &+= 1
    return state
  }

  /// The state with the token redacted.
  public var description: String {
    "PushState(token=\(token == nil ? "none" : "<redacted>"), "
      + "apnsContacted=\(apnsContacted), pendingRegister=\(pendingRegister), registerRequests=\(registerRequests), "
      + "pendingUnregister=\(pendingUnregister), "
      + "registeredDay=\(registeredDay.map(String.init) ?? "null"), "
      + "registeredWakes=\(registeredWakes.map(\.wire).sorted()), "
      + "currentKey=\(currentKey?.wire ?? "null"), "
      + "voip=\(voip.map { $0.key?.wire ?? "no key" } ?? "null"), "
      + "pendingLogoutCleanUp=\(pendingLogoutCleanUp), "
      + "kindsShown=\(NotificationKind.allCases.filter(kindsShown.contains).map(\.rawValue)), "
      + "quietUntilMs=\(quietUntilMs), soleChat=\(soleChat == nil ? "none" : "set"), "
      + "cancelledRings=\(cancelledRings.count), finishedRings=\(finishedRings.count), "
      + "dismissHeld=\(dismissHeld))"
  }

  public var debugDescription: String { description }

  /// The fields with the token redacted, for `dump` and the debugger.
  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "token": token == nil ? "none" : "<redacted>",
        "apnsContacted": apnsContacted,
        "pendingRegister": pendingRegister,
        "registerRequests": registerRequests,
        "pendingUnregister": pendingUnregister,
        "registeredDay": registeredDay as Any,
        "registeredWakes": registeredWakes,
        "currentKey": currentKey as Any,
        "voip": voip?.key as Any,
        "pendingLogoutCleanUp": pendingLogoutCleanUp,
        "kindsShown": kindsShown,
        "quietUntilMs": quietUntilMs,
        "soleChat": soleChat == nil ? "none" : "set",
        "cancelledRings": cancelledRings.count,
        "finishedRings": finishedRings.count,
      ],
      displayStyle: .struct
    )
  }
}
