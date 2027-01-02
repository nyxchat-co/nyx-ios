@preconcurrency import Navia
import NyxDomain
import NyxFoundation

/// Thrown by `NaviaManager`'s `IfOpen` operations (`packRoutedIfOpen`, `packDirectIfOpen`,
/// `unpackMessageIfOpen`, `getIfOpen`, `insertIfOpen`, `updateIfOpen`, `removeIfOpen`, `removeDidKeysIfOpen`) when Navia
/// is not open: the port of nyx-android's `NaviaClosedException`. Those operations never open
/// Navia, so this is how their caller learns that the store is closed, as it is behind the app
/// lock. It carries no ids, DIDs or message text.
///
/// It is not a `DidCommError`, since a closed Navia says nothing about the frame: the socket's
/// decode stage catches it on its own, before it settles an unpack failure, so a frame that finds
/// Navia closed is never counted or ACKed.
public struct NaviaClosedError: Error, Sendable, Hashable, CustomStringConvertible {
  public init() {}

  /// `Navia is closed`, the Android exception's message.
  public var message: String { "Navia is closed" }

  public var description: String { message }
}

/// Thrown by `NaviaManager.packRouted` and `packRoutedIfOpen` when the recipient's DID document
/// names a mediator other than this build's own: nyx-android's `ForeignMediatorException`. The app
/// has one socket, to its own mediator, so a frame for another one is not sent: it would reach a
/// mediator that does not host the recipient, or none.
///
/// It names no endpoint and no DID: a peer's service endpoint and the DID that carries it are the
/// metadata this app keeps out of logs and crash reports.
public struct ForeignMediatorError: Error, Sendable, Hashable, CustomStringConvertible {
  public init() {}

  /// `The recipient names another mediator`, the Android exception's message.
  public var message: String { "The recipient names another mediator" }

  public var description: String { message }
}

/// A failed `NaviaManager.initialize()`: nyx-android's `RuntimeException("Failed to initialize
/// Navia: <type>")`, which names the failure's type and does not attach the failure as its cause.
/// Navia's text can quote DIDs and paths, and a caller logs this error and shows it as the Navia
/// state, so neither the text nor the failure travels in it. A refusal of the key gate at the open
/// (`KeyGate.Site.naviaOpen`) and a cancellation are never wrapped in it.
public struct NaviaInitializationError: Error, Sendable, Hashable, CustomStringConvertible {
  /// `Failed to initialize Navia: <the failure's type>`: a `DidCommError`'s case, otherwise the
  /// type of what preparing the store's directory or deriving the seed threw.
  public let message: String

  init(failure: any Error) {
    message = "Failed to initialize Navia: \(logName(of: failure))"
  }

  public var description: String { message }
}

/// Navia was closed between a lazy operation's open and its call: nyx-android's
/// `IllegalStateException("Navia interface is null after initialization")`.
struct NaviaInterfaceMissingError: Error, Sendable, Hashable, CustomStringConvertible {
  var description: String { "Navia interface is null after initialization" }
}

extension DidCommError {
  /// The error's text, the `Display` of Navia's Rust error: what the Kotlin `DidCommException`
  /// carries as its message. The Swift error's `errorDescription` is a reflected dump instead.
  var message: String {
    switch self {
    case .DatabaseError(let message), .ParsingError(let message),
      .DidGenerationError(let message), .PackingError(let message),
      .UnpackingError(let message), .SenderNotProven(let message), .Expired(let message),
      .NotYetValid(let message), .NotRoutable(let message), .ValidationError(let message),
      .GeneralError(let message):
      message
    }
  }

  /// The case's name, which a log line names where the message could quote a DID or a path.
  var caseName: String {
    switch self {
    case .DatabaseError: "DatabaseError"
    case .ParsingError: "ParsingError"
    case .DidGenerationError: "DidGenerationError"
    case .PackingError: "PackingError"
    case .UnpackingError: "UnpackingError"
    case .SenderNotProven: "SenderNotProven"
    case .Expired: "Expired"
    case .NotYetValid: "NotYetValid"
    case .NotRoutable: "NotRoutable"
    case .ValidationError: "ValidationError"
    case .GeneralError: "GeneralError"
    }
  }

  /// Whether the message contains `not found` in any case: Android's
  /// `e.message?.contains("not found", ignoreCase = true)`, how Askar words a missing entry.
  var saysNotFound: Bool {
    message.containsIgnoringCase(Self.notFound)
  }

  /// How Askar words an entry it does not hold, as Navia's error message carries it.
  static let notFound = "not found"
}

/// Navia's error is written by its case wherever it is logged or turned into a domain error
/// (`NameOnlyError`): its message and its reflected description quote DIDs, keys and paths. The
/// conformance is retroactive: the error is the binding's and the protocol NyxFoundation's, and the
/// layers that read the name (logs, domain errors) cannot import the binding.
// swift-format-ignore: AvoidRetroactiveConformances
extension DidCommError: @retroactive NameOnlyError {
  public var failureName: String { caseName }
}

/// A `DatabaseError` names SQLite's code in its text (`(code: 5) database is locked`), the one part
/// of it that is read, so that a busy or full store is told from one that will fail again.
// swift-format-ignore: AvoidRetroactiveConformances
extension DidCommError: @retroactive SQLiteCodedError {
  public var sqliteCode: Int? {
    guard case .DatabaseError(let message) = self,
      let found = message.firstMatch(of: /\(code: ([0-9]+)\)/)
    else { return nil }
    return Int(found.output.1)
  }
}

/// Kotlin's `e.message` for an error from Navia or the manager: a `DidCommError`'s own message,
/// otherwise what `throwableMessage(_:)` reads; nil for an error without one.
func naviaMessage(of error: any Error) -> String? {
  if let navia = error as? DidCommError { return navia.message }
  return throwableMessage(error)
}

/// What a log line and a domain error name a failure by: a `DidCommError`'s case, otherwise the
/// error's type (`errorTypeName(_:)`). Never its message, which can quote a DID, a key or a path.
func logName(of error: any Error) -> String {
  errorTypeName(error)
}

extension String {
  /// Kotlin's `contains(needle, ignoreCase = true)` for a `needle` of ASCII spaces and of ASCII
  /// letters other than `i`, `k` and `s`, which Kotlin's per-character rule (`uppercaseChar`, then
  /// `lowercaseChar`) matches with their ASCII other case only: `ı`, the Kelvin sign and `ſ` fold
  /// onto `i`, `k` and `s`, and no other character folds onto an ASCII letter. Compared on UTF-16
  /// code units, as Kotlin compares.
  func containsIgnoringCase(_ needle: String) -> Bool {
    let pattern = needle.utf16.map(Self.asciiLowercased)
    if pattern.isEmpty { return true }
    let text = utf16.map(Self.asciiLowercased)
    guard pattern.count <= text.count else { return false }
    for start in 0...(text.count - pattern.count)
    where text[start..<(start + pattern.count)].elementsEqual(pattern) {
      return true
    }
    return false
  }

  private static func asciiLowercased(_ unit: UTF16.CodeUnit) -> UTF16.CodeUnit {
    (0x41...0x5A).contains(unit) ? unit + 0x20 : unit
  }
}

/// How a failure of `NaviaManager.unpackMessageIfOpen` bears on the frame (`unpackFailureKind(of:)`).
public enum UnpackFailureKind: Sendable, Hashable {
  /// A fault of the frame itself, which no redelivery changes.
  case frameFault

  /// A verdict of this device's clock on the frame: expired, or created too far ahead.
  case timeVerdict

  /// Any other failure, which may clear.
  case other
}

extension NaviaManager {
  /// How `error`, from `unpackMessageIfOpen`, bears on the frame it came from.
  ///
  /// A fault of the frame itself, which no redelivery changes: Navia's `UnpackingError`
  /// (malformed, a wrong signature, addressed to keys this store does not hold, an illegal
  /// argument, unsupported or incompatible crypto, a DID of a method Navia's resolver refuses) and
  /// `SenderNotProven` (no authcrypt layer that proves the `from`). A time verdict, which this
  /// device's clock decides: `Expired`, `NotYetValid`. Every other failure may clear, a
  /// `DatabaseError` among them: nyx-android's `DidCommException` subtypes against the rest.
  public static func unpackFailureKind(of error: any Error) -> UnpackFailureKind {
    switch error as? DidCommError {
    case .UnpackingError, .SenderNotProven: .frameFault
    case .Expired, .NotYetValid: .timeVerdict
    default: .other
    }
  }

  /// What a log line names `error` by: a `DidCommError`'s case, otherwise the error's type. Never
  /// its message, which can quote a DID, a key or a path.
  public static func failureName(of error: any Error) -> String {
    logName(of: error)
  }

  /// Whether `error`, from `get(category:key:)` or `getIfOpen(category:key:)`, says the store holds
  /// no such entry: a `DidCommError` whose message contains `not found` in any case, which
  /// `NaviaRepositoryImpl.getSecureData` reads as nil, as Android's does.
  public static func isMissingEntry(_ error: any Error) -> Bool {
    (error as? DidCommError)?.saysNotFound == true
  }

  /// Kotlin's `e.message` for `error`, from Navia or the manager: a `DidCommError`'s own message,
  /// otherwise what `throwableMessage(_:)` reads; nil for an error without one. Navia's message can
  /// quote a DID, a key or a path, so it is not public: no caller outside the module reads it, and
  /// `LogPrivacyGuardTests` flags a log line or a string that does.
  static func failureMessage(of error: any Error) -> String? {
    naviaMessage(of: error)
  }
}

/// Thrown by the main socket's pack functions of `NaviaManager` (`packRouted`, `packRoutedIfOpen`,
/// `packDirect`, `packDirectIfOpen`, `packSelfProbeIfOpen`) when the sender is a whistle account.
/// A whistle account speaks to the mediator's onion service only: one frame from it on the main
/// socket would link it to this device's own account for good. It is thrown before the ratchet
/// seals anything, so the refused message leaves no session state behind. It names no DID.
public struct WhistleDidOnMainSocketError: Error, Sendable, Hashable, CustomStringConvertible {
  public init() {}

  /// `A whistle account does not speak on the main socket`, the Android exception's message.
  public var message: String { "A whistle account does not speak on the main socket" }

  public var description: String { message }
}

/// A whistle pack from a DID that is not a whistle account.
public struct NotAWhistleDidError: Error, Sendable, Hashable, CustomStringConvertible {
  public init() {}

  public var description: String { "A whistle pack needs a whistle DID" }
}

/// Thrown by the main socket's pack functions of `NaviaManager` when the sender is a mailbox
/// account: a mailbox speaks on its own onion socket only, and one frame from it on the main socket
/// would tie it to this device's account. Thrown before the ratchet seals anything. It names no
/// DID.
public struct MailboxDidOnMainSocketError: Error, Sendable, Hashable, CustomStringConvertible {
  public init() {}

  public var description: String { "A mailbox account does not speak on the main socket" }
}

/// A mailbox pack from a DID that is not a mailbox account.
public struct NotAMailboxDidError: Error, Sendable, Hashable, CustomStringConvertible {
  public init() {}

  public var description: String { "A mailbox pack needs a mailbox DID" }
}
