import NyxFoundation

/// What a paired transfer hands over: the 32-byte archive `key` and the `stream` to read or write.
/// The holder wipes `key` after use.
///
/// One holder takes a link, from `awaitChannel()`, and nobody else sees it: the class is
/// `@unchecked Sendable` only so that the call can hand it across, and its key is read and wiped
/// by that holder alone.
public final class TransferLink<Stream: Sendable>: @unchecked Sendable, CustomStringConvertible {
  public let key: SecretBytes
  public let stream: Stream

  public init(key: SecretBytes, stream: Stream) {
    self.key = key
    self.stream = stream
  }

  public var description: String { "TransferLink" }
}

/// One device-to-device session, whichever side.
public protocol TransferSession: AnyObject, Sendable {
  /// The state now. Android's `StateFlow` value.
  var state: DeviceTransferState { get }

  /// `state`, the current value first and then each change. Android's `StateFlow`: each call
  /// returns a new stream, which ends when its reader is cancelled.
  func observeState() -> AsyncStream<DeviceTransferState>

  /// Ends the session in `failed(.cancelled)` unless it already ended.
  func cancel()
}

/// The old phone's side: shows the QR, confirms the SAS, writes the archive. See `TransferServer`.
public protocol TransferSender: TransferSession {
  /// Starts listening and returns the QR text.
  ///
  /// - Throws: `DeviceTransferException` when there is no network.
  func open() async throws -> String

  /// True when `typedDigits` match the new phone's six digits; the third wrong entry ends the
  /// session.
  func confirmSas(_ typedDigits: String) -> Bool

  func rejectSas()

  /// Waits for the SAS and returns the link to write the archive to.
  func awaitChannel() async throws -> TransferLink<any ArchiveByteSink>

  /// True only for the new phone's valid completion acknowledgement within `timeout`.
  func awaitImported(timeout: Duration) async -> Bool
}

/// The new phone's side: dials the scanned code, shows the SAS, reads the archive. See
/// `TransferClient`.
public protocol TransferReceiver: TransferSession {
  func connect(qr: String) async throws

  func awaitChannel() async throws -> TransferLink<any ArchiveByteSource>

  /// Tells the old phone the import is committed.
  func sendImported() async throws
}

/// Makes transfer sessions. A new session replaces nothing: callers hold at most one.
///
/// `skipSas` is the link mode of a main device and its linked device (navia's
/// `docs/protocol.md`, 7.7): the code reached the other device over an authenticated link pair, not
/// through a camera, so no six digits are shown or compared. It is never set for a transfer to a
/// new phone, where the camera read and the digits are what stop a stranger on the LAN.
public protocol TransferSessions: Sendable {
  func newSender(skipSas: Bool) -> any TransferSender

  /// In the link mode nobody started the dial, so it goes to an address of a network this device
  /// is on, or nowhere.
  func newReceiver(skipSas: Bool) -> any TransferReceiver

  /// Whether this device is on a network where a receiver of the link mode could reach another.
  func hasLocalNetwork() async -> Bool
}

extension TransferSessions {
  public func newSender() -> any TransferSender { newSender(skipSas: false) }

  public func newReceiver() -> any TransferReceiver { newReceiver(skipSas: false) }
}

/// The windows of a phone-to-phone transfer that the screens show or wait for.
public enum TransferTiming {
  /// How long the QR code lives on the old phone.
  public static let qrTtlSeconds = 120

  /// How long the old phone waits for the new phone to say the import is committed.
  public static let importAck: Duration = .milliseconds(120_000)
}

/// Takes the mediator socket down and keeps it down while the old phone streams its archive, so no
/// message arrives on a phone that is about to be erased after the archive was cut: the mediator
/// keeps it queued for the new phone. Push wakes and redials cannot revive a held socket.
public protocol SocketHold: Sendable {
  /// Disconnects, lets a message in hand finish, and keeps the socket down until `release`.
  func holdDown() async

  /// Lifts the hold and, when `reconnect`, dials again: the transfer failed and this phone stays.
  func release(reconnect: Bool)
}

/// Erases every trace of the account from this phone. The one place that knows where those traces
/// are.
public protocol DeviceWipe: Sendable {
  /// Closes Navia and the database, then deletes the database, the Navia store, the attachments,
  /// every preferences file and every Keychain item of the app. Nothing of the old session works
  /// once this returns.
  func wipe() async throws
}

/// Why this phone was erased, where Welcome says so.
public enum ErasedNotice: String, Sendable, Equatable {
  /// Its account moved to another phone.
  case moved
  /// It was joining an account as a linked device, and the join did not finish.
  case linkUnfinished = "link_unfinished"
  /// The same, because this phone had no room for the account.
  case linkNoSpace = "link_no_space"
}

/// A one-shot note that survives the erase of the phone, so Welcome can say so. It sits outside
/// everything the wipe deletes.
public protocol ErasedNoticeStore: Sendable {
  func mark(_ notice: ErasedNotice)

  /// The notice once after `mark`, then nil.
  func consume() -> ErasedNotice?
}

/// Keeps the app running through a long job: a transfer session, a backup file being written or
/// restored. The port of nyx-android's `TransferForeground`, whose foreground service the iOS app
/// replaces with the screen kept on and a background task for a short absence. A transfer session
/// starts the same hold itself, through the hooks of `TransferSessionsImpl`.
///
/// Each `start` is matched by one `stop`. The hold lasts while any start is open.
public protocol TransferForeground: Sendable {
  /// Starts a hold. `onExpiry` runs when the system ends the grace period the app has in the
  /// background, which stops the job: it cancels the work. `sending` is whether the job gives data
  /// away, which the hold records and does not act on.
  func start(sending: Bool, onExpiry: @escaping @Sendable () -> Void)

  /// Ends the latest hold that is open.
  func stop()
}

/// Takes the app to Welcome, on a phone that was just erased: what the restart that nyx-android's
/// `AppRestarter` ends the process with lands on. iOS has no restart, so the erase happens in the
/// process and the whole back stack is replaced.
public protocol ErasedPhoneRouting: Sendable {
  func routeToWelcome()
}
