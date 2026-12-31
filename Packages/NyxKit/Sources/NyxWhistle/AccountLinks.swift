import NyxDomain
import NyxProtocol

/// The data layer's one `WhistleWire` and the session's one `WhistleSession` over both kinds of
/// link: a DID that is a mailbox goes to `MailboxLinks`, every other goes to `WhistleLinks`. The
/// choke points that send from one of our DIDs (`NaviaControlWire`, `RatchetInitSender`, the send
/// routes, the features and the receipts) ask `carries(_:)` once and need not know which kind it
/// is. What only a whistle does (waking, holding) goes to the whistles; a wait for a link goes to
/// the kind the DID is.
public final class AccountLinks: WhistleWire, WhistleSession, WhistleControl, Sendable {
  private let whistles: WhistleLinks
  private let mailboxes: MailboxLinks

  public init(whistles: WhistleLinks, mailboxes: MailboxLinks) {
    self.whistles = whistles
    self.mailboxes = mailboxes
  }

  public func onSessionOpen() {
    whistles.onSessionOpen()
    mailboxes.onSessionOpen()
  }

  public func onSessionClosed() async {
    await whistles.onSessionClosed()
    await mailboxes.onSessionClosed()
  }

  public func carries(_ did: String) async throws -> Bool {
    if try await mailboxes.carries(did) { return true }
    return try await whistles.carries(did)
  }

  public func isUp(_ whistleDid: String) -> Bool {
    whistles.isUp(whistleDid) || mailboxes.isUp(whistleDid)
  }

  public func awaitUp(_ whistleDid: String, timeout: Duration) async -> Bool {
    do {
      if try await mailboxes.carries(whistleDid) {
        return await mailboxes.awaitUp(whistleDid, timeout: timeout)
      }
    } catch {
      return false
    }
    return await whistles.awaitUp(whistleDid, timeout: timeout)
  }

  /// `awaitUp(_:timeout:)` for a turn of the transfers, whose dial `giveUp(_:)` then drops.
  public func awaitUpForTurn(_ did: String, timeout: Duration) async -> Bool {
    do {
      if try await mailboxes.carries(did) {
        return await mailboxes.awaitUpForTurn(did, timeout: timeout)
      }
    } catch {
      return false
    }
    return await whistles.awaitUpForTurn(did, timeout: timeout)
  }

  public func wake(_ whistleDid: String) {
    whistles.wake(whistleDid)
  }

  /// Drops what asks for the link of `did` to be dialled, after a dial that did not come up: what
  /// it owes stays queued for a later dial. A mailbox's below Maximum goes on waiting.
  public func giveUp(_ did: String) {
    mailboxes.giveUp(did)
    whistles.giveUp(did)
  }

  public func send(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> AckResult
  {
    if try await mailboxes.carries(whistleDid, openNavia: openNavia) {
      return try await mailboxes.send(
        mailboxDid: whistleDid, to: to, envelope: envelope, openNavia: openNavia)
    }
    return try await whistles.send(
      whistleDid: whistleDid, to: to, envelope: envelope, openNavia: openNavia)
  }

  public func sendUnconfirmed(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> Bool
  {
    if try await mailboxes.carries(whistleDid, openNavia: openNavia) {
      return try await mailboxes.sendUnconfirmed(
        mailboxDid: whistleDid, to: to, envelope: envelope, openNavia: openNavia)
    }
    return try await whistles.sendUnconfirmed(
      whistleDid: whistleDid, to: to, envelope: envelope, openNavia: openNavia)
  }

  /// A control frame goes on the link of the account it is sent from: a mailbox's, else a
  /// whistle's.
  public func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    if try await mailboxes.carries(whistleDid, openNavia: true) {
      return try await mailboxes.request(
        whistleDid: whistleDid, type: type, requires: requires, members: members, id: id,
        timeout: timeout)
    }
    return try await whistles.request(
      whistleDid: whistleDid, type: type, requires: requires, members: members, id: id,
      timeout: timeout)
  }

  /// The mailboxes whose link is up now.
  public func openMailboxes() -> [String] { mailboxes.openMailboxes() }

  /// The accounts of both kinds whose links authenticate from now on.
  public func authentications() -> AsyncStream<String> {
    let (stream, continuation) = AsyncStream.makeStream(of: String.self)
    let whistleStream = whistles.authentications()
    let mailboxStream = mailboxes.authentications()
    let readers = Task {
      await withTaskGroup(of: Void.self) { group in
        group.addTask { for await did in whistleStream { continuation.yield(did) } }
        group.addTask { for await did in mailboxStream { continuation.yield(did) } }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in readers.cancel() }
    return stream
  }

  /// The mailboxes whose links close because nothing more came on them, from now on.
  public func quietMailboxes() -> AsyncStream<QuietMailbox> { mailboxes.quiet() }

  public func holdFor(_ whistleDid: String, duration: Duration) {
    whistles.holdFor(whistleDid, duration: duration)
  }

  public func wakeAfter(_ whistleDid: String, delay: Duration) {
    whistles.wakeAfter(whistleDid, delay: delay)
  }

  public func retire(_ whistleDid: String) {
    whistles.retire(whistleDid)
    mailboxes.retire(whistleDid)
  }
}
