/// `MailboxDirectory.progress()`.
public struct ObserveMailboxMigrationUseCase: Sendable {
  private let directory: any MailboxDirectory

  public init(directory: any MailboxDirectory) {
    self.directory = directory
  }

  public func callAsFunction() -> AsyncStream<MailboxMigrationProgress> { directory.progress() }
}

/// `MailboxDirectory.mailboxConversationIds()`.
public struct ObserveMailboxConversationsUseCase: Sendable {
  private let directory: any MailboxDirectory

  public init(directory: any MailboxDirectory) {
    self.directory = directory
  }

  public func callAsFunction() -> AsyncStream<Set<String>> { directory.mailboxConversationIds() }
}
