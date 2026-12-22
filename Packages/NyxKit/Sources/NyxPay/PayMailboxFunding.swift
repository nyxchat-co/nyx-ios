import NyxDomain

/// Puts the mark of a new mailbox on it, on its own socket, when the wallet has a token; with none
/// the mailbox stays as it is and the first send that needs the mark pays for it then.
public struct PayMailboxFunding: MailboxFunding {
  private let funding: any PayFunding

  public init(funding: any PayFunding) {
    self.funding = funding
  }

  public func fundNew(mailboxDid: String) async {
    _ = await funding.fund(required: [], optional: [PayMark(did: mailboxDid, kind: .in)])
  }
}
