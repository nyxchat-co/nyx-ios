import NyxDomain
import os

/// Answers every request to fund with the next scripted result, `funded` once the script is out,
/// and keeps what it was asked for.
final class FakePayFunding: PayFunding {
  private let state = OSAllocatedUnfairLock(
    initialState: (results: [PayFundResult](), asked: [[PayMark]](), required: [[PayMark]]()))

  /// The marks of each request, required first.
  var asked: [[PayMark]] { state.withLock { $0.asked } }

  /// The required marks of each request.
  var askedRequired: [[PayMark]] { state.withLock { $0.required } }

  private let forgottenLists = OSAllocatedUnfairLock(initialState: [[String]]())

  /// The DIDs of each request to forget marks.
  var forgotten: [[String]] { forgottenLists.withLock { $0 } }

  func forgetMarks(of dids: [String]) async { forgottenLists.withLock { $0.append(dids) } }

  private let invites = OSAllocatedUnfairLock(
    initialState: (asked: [[OpenInvite]](), kept: [String]()))

  /// The open invites of each request to mark them.
  var askedInvites: [[OpenInvite]] { invites.withLock { $0.asked } }

  /// The invites whose mark was kept for a chat.
  var keptInvites: [String] { invites.withLock { $0.kept } }

  func fundInvites(_ open: [OpenInvite]) async { invites.withLock { $0.asked.append(open) } }

  func keepInviteMark(of did: String) async { invites.withLock { $0.kept.append(did) } }

  private let lookup = OSAllocatedUnfairLock(
    initialState: (@Sendable (String) async throws -> MarkSocket)?.none)

  /// Drops the marks `lookup` finds no socket for, as the wallet's funder does.
  func place(by lookup: @escaping @Sendable (String) async throws -> MarkSocket) {
    self.lookup.withLock { $0 = lookup }
  }

  func fundIfMissing(_ marks: [PayMark]) async -> PayFundResult {
    if let lookup = lookup.withLock({ $0 }) {
      for mark in marks where (try? await lookup(mark.did)) ?? .unknown == .unknown {
        return .unavailable
      }
    }
    return await fund(required: marks, optional: [])
  }

  func fundIfMissing(_ marks: [PayMark], on socket: MarkSocket) async -> PayFundResult {
    await fund(required: marks, optional: [])
  }

  func script(_ results: PayFundResult...) {
    state.withLock { $0.results = results }
  }

  func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult {
    state.withLock { state in
      state.asked.append(required + optional)
      state.required.append(required)
      return state.results.isEmpty ? .funded : state.results.removeFirst()
    }
  }
}

/// A `MailboxClosing` that holds the mailboxes a test opens and keeps what it is asked to close.
final class FakeMailboxCloser: MailboxClosing {
  private let state = OSAllocatedUnfairLock(
    initialState: (open: Set<String>(), closed: [(ourDid: String, peerDids: [String])]()))

  func open(_ dids: String...) { state.withLock { $0.open.formUnion(dids) } }

  var closed: [(ourDid: String, peerDids: [String])] { state.withLock { $0.closed } }

  func isOpenMailbox(_ did: String) async -> Bool { state.withLock { $0.open.contains(did) } }

  func closeMailbox(ourDid: String, peerDids: [String]) async {
    state.withLock { $0.closed.append((ourDid, peerDids)) }
  }
}
