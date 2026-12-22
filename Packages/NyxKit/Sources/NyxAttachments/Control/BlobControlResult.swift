import NyxProtocol

/// A grant to upload one object, from `blob-upload-grant` (`docs/protocols/attachments.md`,
/// "Mediator control frames and transport").
///
/// Its description names the transport and the times only, and its mirror nothing more: the blob
/// id, the URL and the token stay out.
public struct BlobUploadGrant: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// The id the mediator minted for the object.
  public let blobId: String
  /// The resumable session (`gcs`) or the relay handle and token.
  public let target: BlobTarget
  /// How long the session or the token lasts, counted on this device's clock from the moment the
  /// grant arrived.
  public let validForSeconds: Int64
  /// How long the mediator keeps the object after the upload, R.
  public let retentionDays: Int

  public init(blobId: String, target: BlobTarget, validForSeconds: Int64, retentionDays: Int) {
    self.blobId = blobId
    self.target = target
    self.validForSeconds = validForSeconds
    self.retentionDays = retentionDays
  }

  public var description: String {
    "BlobUploadGrant(transport=\(target.transport.wire), validForSeconds=\(validForSeconds), "
      + "retentionDays=\(retentionDays))"
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "transport": target.transport, "validForSeconds": validForSeconds,
        "retentionDays": retentionDays,
      ])
  }
}

/// A grant to download one object, from `blob-download-grant` (`docs/protocols/attachments.md`,
/// "Mediator control frames and transport"): the port of nyx-android's `BlobDownloadGrant`.
///
/// Its description names the transport and the times only, and its mirror nothing more.
public struct BlobDownloadGrant: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// The blob it grants, the one asked for.
  public let blobId: String
  /// The signed URL (`gcs`) or the relay handle and token.
  public let target: BlobTarget
  /// The object's length, the same as the descriptor's `ct_size`.
  public let ciphertextSize: Int64
  /// How long a `gcs` download may take to start, or a relay token lasts.
  public let validForSeconds: Int64
  /// How long the blob has left, in whole days.
  public let expiresInSeconds: Int64

  public init(
    blobId: String,
    target: BlobTarget,
    ciphertextSize: Int64,
    validForSeconds: Int64,
    expiresInSeconds: Int64
  ) {
    self.blobId = blobId
    self.target = target
    self.ciphertextSize = ciphertextSize
    self.validForSeconds = validForSeconds
    self.expiresInSeconds = expiresInSeconds
  }

  public var description: String {
    "BlobDownloadGrant(transport=\(target.transport.wire), ciphertextSize=\(ciphertextSize), "
      + "validForSeconds=\(validForSeconds), expiresInSeconds=\(expiresInSeconds))"
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "transport": target.transport, "ciphertextSize": ciphertextSize,
        "validForSeconds": validForSeconds, "expiresInSeconds": expiresInSeconds,
      ])
  }
}

/// What one `blob-*` request came to.
public enum BlobControlResult<Value: Sendable>: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible, CustomReflectable
{
  /// The mediator granted it: a grant, or `Void` for a delete.
  case success(Value)

  case failed(BlobControlFailure)

  /// The failure, or nil for a success.
  public var failure: BlobControlFailure? {
    if case .failed(let failure) = self { failure } else { nil }
  }

  /// The value, or nil for a failure.
  public var value: Value? {
    if case .success(let value) = self { value } else { nil }
  }

  /// The result as Android's `toString()` writes it, with the value's own description, which for
  /// a grant names the transport and the times only, and nothing for a delete.
  public var description: String {
    switch self {
    case .success(let value):
      if let grant = value as? any CustomStringConvertible {
        "Success(value=\(grant.description))"
      } else {
        "Success"
      }
    case .failed(let failure): "Failed(failure=\(failure))"
    }
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    switch self {
    case .success(let value):
      Mirror(self, children: ["value": value as Any], displayStyle: .enum)
    case .failed(let failure):
      Mirror(self, children: ["failure": failure], displayStyle: .enum)
    }
  }
}

extension BlobControlResult: Equatable where Value: Equatable {}

/// What a caller does after a failed `blob-*` request (`docs/protocols/attachments.md`, "Mediator
/// control frames and transport"). The raw value is the Kotlin name.
public enum BlobRetry: String, Sendable, Hashable, CaseIterable {
  /// Ask again with a fresh id, after a back-off, or after the `retry_after_s` the NACK named.
  case later = "LATER"

  /// Ask again once a connection newer than this one has authenticated, with its session and a
  /// fresh id.
  case nextConnection = "NEXT_CONNECTION"

  /// Ask no more: the item fails, or for `gone` expires.
  case never = "NEVER"
}

/// Why a `blob-*` request failed: the port of nyx-android's `BlobControlFailure`. None of them
/// names a blob id, a URL or a token.
public enum BlobControlFailure: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// `blob/1` is not served on this connection: its AUTH ACK carried no session, its session
  /// does not list `blob/1`, or the mediator ACKed the request as a type it does not know (the
  /// attachments protocol, "Timeouts and fallbacks"). Nothing was granted.
  ///
  /// `permanent` is true once this connection and the one before it both lacked `blob/1`, the
  /// two-connection rule: the item then fails with "Attachments aren't available on this server
  /// yet."
  case featureMissing(permanent: Bool)

  /// Nothing was written, for the reason `ControlResult.notSent` gave.
  case notSent(ControlResult.Reason)

  /// The request was written and no answer came: it timed out, or `connectionLost` ended its
  /// connection first. The mediator may have handled it, so asking again may be charged twice.
  case unanswered(connectionLost: Bool)

  /// The mediator refused with `code`. `not_callable`, which the mediator never
  /// sends for `blob-*`, arrives as `NackCode.unavailable`, the way a code the type does not
  /// define is read. `retryAfterSeconds` is the NACK's `retry_after_s`; only `rate_limited` and
  /// `unavailable` carry one.
  case refused(code: NackCode, retryAfterSeconds: Int64?)

  /// The answer broke the attachments protocol, for `Problem`; nothing of it is used.
  case badReply(Problem)

  /// The request breaks the attachments protocol and was not sent: `ct_size` out of range, no or
  /// repeated transports, a blob id that is not one.
  case invalidRequest

  /// The part of a reply that broke the attachments protocol. It names a member, never its value.
  /// The raw value is the Kotlin name.
  public enum Problem: String, Sendable, Hashable, CaseIterable {
    /// The reply's type is not the one the request expects.
    case type = "TYPE"

    /// The body is not a JSON object.
    case body = "BODY"

    /// `blob` is missing, not a blob id, or not the blob asked about.
    case blob = "BLOB"

    /// `transport` is missing, unknown, or not one the request listed.
    case transport = "TRANSPORT"

    /// `url` is missing, or not a URL the app follows for that transport.
    case url = "URL"

    /// A relay grant's `token` is missing or not base64url of 32 bytes.
    case token = "TOKEN"

    /// `ct_size` is missing, out of range, or not the descriptor's.
    case ciphertextSize = "CIPHERTEXT_SIZE"

    /// `valid_for`, `expires_in` or `retention_days` is missing or out of range.
    case validity = "VALIDITY"
  }

  /// Over a minute of `rate_limited` is a daily limit.
  private static let dailyLimitSeconds: Int64 = 60

  /// What the caller does next.
  public var retry: BlobRetry {
    switch self {
    case .featureMissing(let permanent): permanent ? .never : .nextConnection
    case .notSent(let reason): Self.retry(after: reason)
    case .unanswered(let connectionLost): connectionLost ? .nextConnection : .later
    case .refused(let code, let retryAfterSeconds): Self.retry(after: code, retryAfterSeconds)
    case .badReply: .later
    case .invalidRequest: .never
    }
  }

  private static func retry(after reason: ControlResult.Reason) -> BlobRetry {
    switch reason {
    case .notConnected, .noSession, .featureNotListed, .sessionClosing, .noSocketDID, .naviaClosed,
      .connectionChanged:
      .nextConnection
    case .packFailed, .idInUse, .socketRefused: .later
    // A blob-* frame is a few hundred bytes; one over the frame budget stays over it
    case .frameTooLarge: .never
    }
  }

  private static func retry(after code: NackCode, _ retryAfterSeconds: Int64?) -> BlobRetry {
    switch code {
    case .invalid, .forbidden, .tooLarge, .gone, .paymentRequired: .never
    case .staleSession: .nextConnection
    // update_required ends with an update; the item waits for it like any later retry
    case .replayed, .unavailable, .notCallable, .updateRequired: .later
    // Over a minute is a daily limit: the item fails, and the wait is kept for its Retry
    // hint
    case .rateLimited: (retryAfterSeconds ?? 0) > dailyLimitSeconds ? .never : .later
    }
  }

  /// The failure as Android's `toString()` writes it.
  public var description: String {
    switch self {
    case .featureMissing(let permanent): "FeatureMissing(permanent=\(permanent))"
    case .notSent(let reason): "NotSent(reason=\(reason.rawValue))"
    case .unanswered(let connectionLost): "Unanswered(connectionLost=\(connectionLost))"
    case .refused(let code, let retryAfterSeconds):
      // Android writes the constant's name, which is the code in upper case
      "Refused(code=\(code.rawValue.uppercased()), retryAfterSeconds="
        + (retryAfterSeconds.map(String.init) ?? "null") + ")"
    case .badReply(let problem): "BadReply(problem=\(problem.rawValue))"
    case .invalidRequest: "InvalidRequest"
    }
  }

  public var debugDescription: String { description }
}
