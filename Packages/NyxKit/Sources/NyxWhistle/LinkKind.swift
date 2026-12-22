import NyxFoundation
import NyxProtocol

/// The two accounts a link serves: a whistle, which speaks to organisations only, and a mailbox of
/// the maximum anonymity mode, which speaks to any contact.
enum LinkKind: Sendable, Hashable {
  case whistle
  case mailbox

  /// The `account` member of the AUTH body; a whistle claims none.
  var accountClaim: String? {
    switch self {
    case .whistle: nil
    case .mailbox: "mailbox"
    }
  }

  /// How long a link of this kind stays open with nothing to do.
  var idleClose: Duration {
    switch self {
    case .whistle: AppConstants.Whistle.linkIdleClose
    case .mailbox: AppConstants.Mailbox.mailboxIdleClose
    }
  }

  /// The bits of proof of work `offer` asks of this account: the lower price for one the mediator
  /// knows, else `bits_new` for a whistle and `bits_box` for a mailbox. Nil when the hello names no
  /// price for it.
  func powBits(of offer: PowOffer, established: Bool) -> Int? {
    if established { return offer.bitsKnown }
    switch self {
    case .whistle: return offer.bitsNew
    case .mailbox: return offer.bitsBox
    }
  }
}
