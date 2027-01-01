import NyxDomain

/// What the link pairs are owed when a connection comes up: the other end of a pair that is over is
/// told, a link that a process or a session did not live to finish is taken up, and the closings of
/// a removed device are presented.
public struct LinkPairUpkeep: UnlinkRetry {
  private let owed: OwedUnlinks
  private let link: @Sendable () -> LinkDeviceUseCase

  private let closes: OwedCloses

  public init(
    owed: OwedUnlinks, link: @escaping @Sendable () -> LinkDeviceUseCase, closes: OwedCloses
  ) {
    self.owed = owed
    self.link = link
    self.closes = closes
  }

  public func run() async {
    await owed.run()
    await link().resume()
    await closes.run()
  }

  /// A link mailbox authenticated: what concerns that pair alone.
  public func run(onLink did: String) async {
    await owed.run(onLink: did)
    await NoMailboxDial.$active.withValue(true) { await link().resume(onLink: did) }
    // Caused by this mailbox: nothing here writes another
    await MailboxReach.$current.withValue(MailboxReach(mailbox: did)) {
      await closes.run(onLink: did)
    }
  }
}
