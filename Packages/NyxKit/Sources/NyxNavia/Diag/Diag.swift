@preconcurrency import Navia
import NyxProtocol
import os

/// Where `Diag` hands its events: the diagnostic log, which lives above the modules that log.
public protocol DiagRecording: Sendable {
  func record(_ code: DiagCode, _ fields: [DiagField])
}

/// The integers the call sites give the table's `route` field: 0 and 1 are a dial's route, and a
/// value is part of the log, so one is added at the end and never renumbered.
public enum DiagRoute {
  public static let clearnet = 0
  public static let onion = 1

  /// The main socket, where the sender does not know which of the two routes it runs on.
  public static let main = 3
}

/// The `outcome` of `call.setup` for the wait of an answered push ring, so the log shows where its
/// time went, with nyx-android's numbers. Those below 7 are a one-to-one call's media.
public enum DiagRingWait {
  /// The call that rang was read: an offer or the start of a group call.
  public static let read = 7

  /// The mediator took the connection.
  public static let connected = 15
}

/// The `outcome` of `call.setup` for one failed try to get into a group call's room, with
/// nyx-android's numbers. 15 is taken (`DiagRingWait`).
public enum DiagGroupJoin {
  /// The connection failed before any answer.
  public static let noAnswer = 8

  /// Nothing came within the time of one try.
  public static let timedOut = 9
  public static let torNotRunning = 10
  public static let http4xx = 11
  public static let http5xx = 12

  /// A 2xx whose grant could not be used, or a redirect.
  public static let badAnswer = 13

  /// The room did not connect.
  public static let media = 14
}

/// The one call that logs a diagnostic event: `Diag.event(.wsClose, (.close, 1006))`.
///
/// An event is a code from navia's closed table and integers: there is no argument that takes text,
/// so an identifier, an address or an error's message has no way in. Only `NyxData/Diag` calls
/// navia's `diagLine` (`DiagGuardTests`), and `NyxLog` never reaches this type.
public enum Diag {
  private static let sink = OSAllocatedUnfairLock<(any DiagRecording)?>(initialState: nil)

  /// The `reason` of `recv.drop` beyond the ratchet's drop reasons, which are numbered from 0.
  public static let dropBareFrame = 8
  public static let dropBadID = 9
  public static let dropClock = 10

  /// The `provider` of `push.token` and the `kind` of `push.wake` for APNs; 0 and 1 are nyx-android's
  /// FCM and UnifiedPush.
  public static let providerAPNs = 2

  /// The `outcome` of `push.wake` for a wake that carries a ring.
  public static let wakeRing = 2

  /// The `op` of `navia.err`: which call of the Navia layer failed.
  public static let opInit = 0
  public static let opPack = 1

  private static let largestValue = Int(UInt16.max)
  private static let largestBucket = 40

  /// Makes `log` the destination of every event. The app does it once at start.
  public static func install(_ log: any DiagRecording) {
    sink.withLock { $0 = log }
  }

  /// A value outside 0...65535 is held to it.
  public static func event(_ code: DiagCode, _ fields: (key: DiagKey, value: Int)...) {
    let fields = fields.map {
      DiagField(key: $0.key, value: UInt16(min(max($0.value, 0), largestValue)))
    }
    sink.withLock { $0 }?.record(code, fields)
  }

  /// The log2 bucket of a size, count or duration, as the table's `bucket` fields want it: 0 for 0,
  /// 1 for 1, 2 for 2 to 3, and so on to 40.
  public static func bucket(_ value: Int) -> Int {
    min(Int.bitWidth - max(value, 0).leadingZeroBitCount, largestBucket)
  }

  /// The place of a NACK code in the protocol's list, which is the same on both apps.
  public static func nack(_ code: NackCode) -> Int {
    NackCode.allCases.firstIndex(of: code) ?? 0
  }

  /// The `err` of an event that names a navia failure: the variant of the error, never its message.
  /// 0 is any other failure. The numbers are those of nyx-android's `naviaErr`.
  public static func naviaErr(_ failure: any Error) -> Int {
    switch failure as? DidCommError {
    case .DatabaseError: return 1
    case .DidGenerationError: return 2
    case .Expired: return 3
    case .GeneralError: return 4
    case .NotRoutable: return 5
    case .NotYetValid: return 6
    case .PackingError: return 7
    case .ParsingError: return 8
    case .SenderNotProven: return 9
    case .UnpackingError: return 10
    case .ValidationError: return 11
    case nil: break
    }
    switch failure as? RatchetError {
    case .BadMac: return 20
    case .BadPickle: return 21
    case .Duplicate: return 22
    case .Gap: return 23
    case .Internal: return 24
    case .InvalidArgument: return 25
    case .Malformed: return 26
    case .MismatchedIdentityKey: return 27
    case .MissingOneTimeKey: return 28
    case .NonContributoryKey: return 29
    case nil: return 0
    }
  }
}
