/// The deletes of the blobs a mailbox chat leaves behind (`docs/protocols/mailboxes.md`), each on
/// its mailbox's own link and nowhere else. By the time one can be asked the chat's rows may be
/// gone, so one that cannot be asked now, its link down, is kept here and asked when that link
/// authenticates. What the process does not live to ask expires on the mediator. No blob id and no
/// DID reaches a log.
public actor MailboxBlobDeletes {
  private let lanes: @Sendable () -> any WhistleBlobLanes
  private let linkUps: @Sendable () -> AsyncStream<String>
  private var owed: [String: [String]] = [:]
  private var listening: Task<Void, Never>?

  /// The deletes on the lanes of `lanes`, asked again for each mailbox `linkUps` names.
  public init(
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    linkUps: @escaping @Sendable () -> AsyncStream<String>
  ) {
    self.lanes = lanes
    self.linkUps = linkUps
  }

  deinit { listening?.cancel() }

  public func delete(_ blobIds: [String], of mailboxDid: String) async {
    listen()
    owed[mailboxDid, default: []] += blobIds
    await ask(mailboxDid)
  }

  private func listen() {
    guard listening == nil else { return }
    let linkUps = linkUps()
    // Detached: what a link's own coming up asks for is not tied to the act that started this
    listening = Task.detached { [weak self] in
      for await did in linkUps { await self?.ask(did) }
    }
  }

  private func ask(_ mailboxDid: String) async {
    guard let blobIds = owed[mailboxDid],
      let grants = lanes().grantsOf(mailboxDid: mailboxDid)
    else { return }
    for blobId in blobIds {
      guard let result = try? await grants.delete(blobId: blobId) else { return }
      if case .failed(let failure) = result {
        switch WhistleBlobDeletes.outcomeOf(failure) {
        case .done: break
        case .later: continue
        case .nextConnection: return
        }
      }
      owed[mailboxDid]?.removeAll { $0 == blobId }
    }
  }
}
