/// This install's push registration with the mediator (`docs/protocols/push.md`, "Registration"):
/// what `push-register` and `push-unregister` tell it, and the token and device push key behind
/// them.
///
/// Every call runs after a PIN: on an authenticated connection, on a change of the privacy level, or
/// at logout.
/// Nothing here opens a Navia or database key; the frames go out through the mediator's control
/// client, which packs them only on a Navia that is open already.
public protocol PushRegistrationRepository: Sendable {
  /// Brings the registration in line with the push intent on the current connection: registers,
  /// refreshes or unregisters as it requires, one push frame at a time. Sends nothing on a
  /// connection whose session does not list `push/1`. At a level without push, it also drops the
  /// push token and both device push keys, once. A deletion the last logout could not make comes
  /// first, whatever the level says, and until it goes through nothing is registered.
  func syncOnConnection() async throws

  /// The privacy level moved to one that does (`allowed`) or does not allow push: records what is
  /// owed at once, then registers or unregisters in the background, on the current connection or
  /// the next one. A move to a level with push also signals `resumed`.
  ///
  /// - Throws: when what is owed could not be recorded.
  func pushAllowanceChanged(to allowed: Bool) async throws

  /// Before the privacy level is raised: takes `dismiss: true` off the registration, waiting at most
  /// 3 s for the mediator's answer, with no wait on a connection that lists no push. What could not
  /// be told stays owed to the next sync. Never throws, and the raise goes on either way.
  func withdrawRingDismiss() async

  /// Yields once each time push comes back after a level without it, to every stream of it taken by
  /// then; nothing is replayed. The re-advertise pass of an authenticated connection iterates it,
  /// so the wake types the level took away come back without waiting for the next connection
  /// (`docs/protocols/push.md`, "Advertise attributes and hints").
  ///
  /// Hot: each access returns a new stream that sees the signals sent from that access on, never an
  /// earlier one. Signals its reader has not taken yet are merged into one, so a reader may take
  /// the stream before it starts iterating: the re-advertise pass takes it before its first pass,
  /// and a resumption during a pass costs one more pass.
  var resumed: AsyncStream<Void> { get }

  /// Logout or account reset: `push-unregister "*"` while a connection that lists `push/1` is up,
  /// then, whether or not it was answered, drops the push token, both device push keys and the
  /// push state. When the token cannot be dropped, its deletion stays owed to the next
  /// `syncOnConnection()`, and wakes post nothing until then. Never throws.
  func removeRegistration() async
}
