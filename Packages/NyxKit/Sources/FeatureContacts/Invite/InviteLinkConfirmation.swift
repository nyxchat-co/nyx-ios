import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import Observation

/// The "Add <name>?" question for an invite link, kept apart from every screen so the app asks it
/// over whatever is up: a link opened from outside and a link read from a QR code wait in the
/// `PendingInviteStore`, and this object turns the one that waits into `link`, which the shell's
/// host shows once the user is past the PIN. Nothing goes to the mediator until `confirm(_:)`.
///
/// The payload behind the question is held here, in memory, and never in the state or a log.
@MainActor
@Observable
public final class InviteLinkConfirmation {
  /// Add is ignored for this long after the question changes, against a tap meant for the last
  /// one, in milliseconds.
  public static let addDebounceMs: Int64 = 500

  /// What `confirm(_:)` made of a tap on Add.
  public enum Outcome: Equatable, Sendable {
    /// Nothing is asked, the name on screen is not the one tapped, or the tap came too soon.
    case ignored
    /// The payload the user said yes to, to go through the connection flow.
    case claimed(String)
    /// The link lapsed or was replaced between the question and the tap.
    case lapsed
  }

  /// The question on screen, or nil.
  public private(set) var link: LinkConfirm?

  /// Whether a question is on screen or waits for the user to get past the PIN.
  public var isAsking: Bool { link != nil }

  private let pendingInvites: PendingInviteStore
  private let currentTimeMillis: @MainActor () -> Int64
  private let reportInvalid: @MainActor () -> Void
  private let log = NyxLog(.contacts)

  @ObservationIgnored private var code: String?
  @ObservationIgnored private var shownAtMs: Int64 = 0
  /// The payload of the link the user last answered, Add or Cancel, and when the camera last read
  /// a QR code that held it. The camera reads the same code frame after frame, so the link is not
  /// offered again while it stays in view: it is let through once the camera has not read it for
  /// the scan cooldown.
  @ObservationIgnored private var answered: (code: String, lastReadAtMs: Int64)?

  /// - Parameters:
  ///   - currentTimeMillis: the wall clock in milliseconds since 1970, for the Add debounce.
  ///   - reportInvalid: shows the "invalid link" notice, for a link that passed the codec but has
  ///     no name to show.
  public init(
    pendingInvites: PendingInviteStore,
    reportInvalid: @escaping @MainActor () -> Void,
    currentTimeMillis: @escaping @MainActor () -> Int64 = {
      Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))
    }
  ) {
    self.pendingInvites = pendingInvites
    self.reportInvalid = reportInvalid
    self.currentTimeMillis = currentTimeMillis
  }

  /// Follows the store until the task is cancelled, asking about each link that waits.
  public func observe() async {
    for await waiting in pendingInvites.awaiting {
      guard let waiting else {
        code = nil
        link = nil
        continue
      }
      guard let name = Self.name(of: waiting) else {
        // A link that passed the codec but not this parse: nothing to confirm
        pendingInvites.cancel()
        reportInvalid()
        log.debug("[INVITE_LINK] Waiting invite has no readable name, shown as invalid")
        continue
      }
      log.debug("[INVITE_LINK] Waiting invite is up for confirmation")
      code = waiting
      shownAtMs = currentTimeMillis()
      link = LinkConfirm(name: name)
    }
  }

  /// The inviter's name in `code`, cleaned for display, or nil when the payload does not parse or
  /// the name is blank.
  private static func name(of code: String) -> String? {
    guard let name = try? InviteQrPayload(parsing: code).getString("name") else { return nil }
    let sanitized = DisplayNameSanitizer.sanitize(name)
    return KotlinText.isBlank(sanitized) ? nil : sanitized
  }

  /// The user tapped Add on the question that showed `shownName`. It claims the exact payload that
  /// was shown: a tap on a name that was swapped for a newer offer, or one within `addDebounceMs`
  /// of the question changing, is ignored, and the screen keeps asking about what is current.
  public func confirm(_ shownName: String) -> Outcome {
    guard let current = link, let code else { return .ignored }
    guard KotlinText.equals(current.name, shownName) else { return .ignored }
    guard currentTimeMillis() &- shownAtMs >= Self.addDebounceMs else { return .ignored }
    answered = (code, currentTimeMillis())
    self.code = nil
    link = nil
    guard let claimed = pendingInvites.claim(expected: code) else {
      reportInvalid()
      return .lapsed
    }
    return .claimed(claimed)
  }

  /// The user said no: the link is forgotten.
  public func dismiss() {
    if let code { answered = (code, currentTimeMillis()) }
    pendingInvites.cancel()
    code = nil
    link = nil
  }

  /// Whether the user just answered `invite` and the camera still has it in view, so it is not
  /// asked about again. Each read of it keeps the answer fresh until the camera has lost it for
  /// `cooldownMs`.
  public func wasJustAnswered(_ invite: String, cooldownMs: Int64) -> Bool {
    let now = currentTimeMillis()
    guard let answered, KotlinText.equals(answered.code, invite),
      now &- answered.lastReadAtMs < cooldownMs
    else { return false }
    self.answered?.lastReadAtMs = now
    return true
  }

  /// A link whose flow could not send waits again, so "Add <name>?" shows once more and the link
  /// need not be opened a second time. A newer link that waits is left.
  public func keep(_ invite: String) {
    guard !pendingInvites.isWaiting else { return }
    pendingInvites.offer(invite)
  }

  /// A link read from a QR code waits like one opened from outside, and is asked about by the
  /// same question.
  public func offerScanned(_ invite: String) {
    answered = nil
    pendingInvites.offer(invite)
  }
}
