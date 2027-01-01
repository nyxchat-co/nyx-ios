/// Why a device-to-device transfer ended without finishing. None of them carries an address, a
/// key or a code: the UI maps each to a fixed text. The port of nyx-android's `TransferFailure`
/// (`domain/transfer/TransferState.kt`), named for the device transfer because NyxDomain's
/// `TransferState` is an attachment's and NyxAttachments has a `TransferFailure` of its own.
public enum DeviceTransferFailure: Sendable, Equatable, CaseIterable {
  /// The scanned code is not a Nyx transfer code, is malformed, expired, or names a non-LAN address.
  case invalidQr

  /// The 120 second window of the code ran out, or the SAS was not confirmed in time.
  case expired

  /// The old phone has no private network address to listen on (no Wi-Fi, no hotspot), or the
  /// system refused this phone's access to the local network.
  case noNetwork

  /// None of the addresses in the code accepted a connection.
  case unreachable

  /// Every address in the code refused the connection: nothing listens under the code any more.
  case refused

  /// The other side failed the key proof or the confirmation, so nothing was exchanged.
  case authFailed

  /// The user of the old phone said the six digits do not match.
  case sasRejected

  /// The other side sent something that is not the transfer protocol.
  case protocolViolation

  /// The other side closed the connection before the transfer ended.
  case peerClosed

  /// The connection stalled.
  case timedOut

  /// This side cancelled.
  case cancelled

  /// Any other network error.
  case io
}

/// The state of one device-to-device transfer, the same type on both phones: nyx-android's
/// `TransferState`.
///
/// Old phone: `idle -> listening(qr) -> paired(sas) -> confirmed -> streaming(bytes) -> done |
/// failed`. New phone: `idle -> connecting -> paired(sas) -> confirmed -> streaming(bytes) -> done
/// | failed`.
///
/// `confirmed` on the new phone means the old phone's user confirmed the SAS and proved it holds
/// the session key. `streaming.bytes` counts the archive bytes sent or received so far.
/// `listening` and `paired` carry secrets, so neither description says anything of them.
public enum DeviceTransferState: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  case idle

  /// Old phone: listening, `qr` is the text to render as a QR code.
  case listening(qr: String)

  /// New phone: dialing the addresses of the scanned code.
  case connecting

  /// Both sides hold a key; `sas` is the six digits to show and compare.
  case paired(sas: String)

  case confirmed

  case streaming(bytes: Int64)

  case done

  case failed(DeviceTransferFailure)

  public var isTerminal: Bool {
    switch self {
    case .done, .failed: true
    default: false
    }
  }

  /// The name of the state alone, as Android's `toString` of `Listening` and `Paired` is.
  public var description: String {
    switch self {
    case .idle: "idle"
    case .listening: "listening"
    case .connecting: "connecting"
    case .paired: "paired"
    case .confirmed: "confirmed"
    case .streaming: "streaming"
    case .done: "done"
    case .failed: "failed"
    }
  }

  public var debugDescription: String { description }
}

/// Thrown by the transfer calls that suspend; `failure` is also the `failed` state: nyx-android's
/// `TransferException`.
public struct DeviceTransferException: Error, Sendable, Equatable {
  public let failure: DeviceTransferFailure

  public init(_ failure: DeviceTransferFailure) {
    self.failure = failure
  }
}

/// What a transfer session throws when it is used against its contract, not for a failure of the
/// transfer: Kotlin's `IllegalStateException` of `check(...)`.
public enum DeviceTransferUsageError: Error, Sendable, Equatable {
  /// A session is single use: it was opened or connected before.
  case singleUse
}
