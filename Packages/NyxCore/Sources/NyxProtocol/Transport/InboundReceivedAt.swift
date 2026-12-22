import NyxFoundation

/// When the mediator accepted an inbound message from its sender.
///
/// A message that waited in the mediator's queue while this device was offline would otherwise show
/// the time it was fetched, not the time it was sent. The mediator's delivery frame carries
/// `received_at`, unix milliseconds, next to `delivery_id`; the inbound pipeline reads it and writes
/// it into the handler document under `fieldReceivedAt`. Only the document of a message that
/// unpacked carries it: a raw frame that claims it has it removed, like the sender proof. An older
/// mediator sends none, and the message is then stamped with the time it arrived.
///
/// A message the sender sent again, after the pair's sessions were reset (a resend of history) or
/// from its outbox (a replay of a message written offline or that failed), carries the time it was
/// written under `fieldSentAt`, inside the sealed inner message, and is stamped with that instead,
/// so it sits where it was written and not at the time of the resend.
public enum InboundReceivedAt {
  /// Top-level field of the handler document, and of the mediator's delivery frame.
  public static let fieldReceivedAt = "received_at"

  /// Top-level field of the handler document: when the sender wrote the message, set on a resend
  /// or a replay only.
  public static let fieldSentAt = "sent_at"

  /// 2020-01-01: the app did not exist before it, so an earlier value is garbage.
  static let earliestMillis: Int64 = 1_577_836_800_000

  /// 2100-01-01: far past any clock, so a later value is garbage rather than a far-future time.
  static let latestMillis: Int64 = 4_102_444_800_000

  /// `value` as a time, or nil when it is not a JSON integer within a sane range. A number with a
  /// fraction or an exponent, a string and a boolean all read as absent.
  public static func parse(_ value: JSONValue?) -> Int64? {
    guard case .integer(let millis) = value else { return nil }
    return (earliestMillis...latestMillis).contains(millis) ? millis : nil
  }

  /// The time the pipeline wrote into `message`, or nil when it carries none or an unusable one.
  public static func of(_ message: JSONObject) -> Int64? {
    parse(message.opt(fieldReceivedAt))
  }

  /// The timestamp a stored inbound message gets: the mediator's time, never later than `now`
  /// (a mediator clock ahead of ours must not put a message in the future), and `now` when there is
  /// no usable one. A resend or a replay gets the time it was written instead, but never later than
  /// that and never further back than a resend reaches (`AppConstants.Ratchet.resendMaxAge`): the
  /// sender names it, so it cannot be trusted to put a message anywhere it likes.
  public static func timestampOf(_ message: JSONObject, now: Int64) -> Int64 {
    let received = min(of(message) ?? now, now)
    guard let sent = parse(message.opt(fieldSentAt)) else { return received }
    let earliest = received - AppConstants.Ratchet.resendMaxAge.wholeMilliseconds
    return min(max(sent, earliest), received)
  }
}
