import NyxDomain

/// What the link pairs are owed when a connection comes up: the other end of a pair that is over is
/// told, and a link that a process or a session did not live to finish is taken up.
public struct LinkPairUpkeep: UnlinkRetry {
  private let owed: OwedUnlinks
  private let link: @Sendable () -> LinkDeviceUseCase

  public init(owed: OwedUnlinks, link: @escaping @Sendable () -> LinkDeviceUseCase) {
    self.owed = owed
    self.link = link
  }

  public func run() async {
    await owed.run()
    await link().resume()
  }

  /// A link mailbox authenticated: what concerns that pair alone.
  public func run(onLink did: String) async {
    await owed.run(onLink: did)
    await NoMailboxDial.$active.withValue(true) { await link().resume(onLink: did) }
  }
}
