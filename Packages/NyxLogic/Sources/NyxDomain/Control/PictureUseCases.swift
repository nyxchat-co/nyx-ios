import Foundation

/// Makes the picture that travels from the bytes of a photo the user picked, or nil when the photo
/// is refused: `AvatarMaker`.
public typealias AvatarMaking = @Sendable (Data) async -> Data?

/// Sets or removes our profile picture and sends it to the contacts we show it to. The change is
/// stored and queued in one transaction, then the outbox is flushed on a task of its own.
public struct SetProfilePictureUseCase: Sendable {
  private let controlOutbox: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(controlOutbox: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.controlOutbox = controlOutbox
    self.flush = flush
  }

  /// - Parameter jpeg: the picture `AvatarMaker` made, or nil to remove ours.
  /// - Returns: false when the revision cannot move on and nothing was written.
  public func callAsFunction(_ jpeg: Data?) async throws -> Bool {
    let set = try await controlOutbox.setAvatar(jpeg)
    if set { Task { [flush] in _ = try? await flush() } }
    return set
  }
}

/// Shows or hides our picture to one contact.
public struct SetContactPictureSharingUseCase: Sendable {
  private let controlOutbox: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(controlOutbox: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.controlOutbox = controlOutbox
    self.flush = flush
  }

  public func callAsFunction(conversationId: String, share: Bool) async throws -> Bool {
    let set = try await controlOutbox.setShareAvatar(conversationId: conversationId, share: share)
    if set { Task { [flush] in _ = try? await flush() } }
    return set
  }
}

/// Sets or removes the picture of a group we created and sends it to its members. Only the creator
/// may: the repository refuses anyone else.
public struct SetGroupPictureUseCase: Sendable {
  private let controlOutbox: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(controlOutbox: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.controlOutbox = controlOutbox
    self.flush = flush
  }

  public func callAsFunction(groupId: String, jpeg: Data?) async throws -> Bool {
    let set = try await controlOutbox.setGroupAvatar(groupId: groupId, jpeg: jpeg)
    if set { Task { [flush] in _ = try? await flush() } }
    return set
  }
}

/// Whether the user has been told, once, that a picture shown to contacts lets two of them tell
/// they know the same person: the first picture set shows the notice, and no later one does.
public protocol PictureNoticeRepository: Sendable {
  /// - Throws: when the store cannot be read.
  func hasSeen() throws -> Bool

  /// - Throws: when the store refuses the write.
  func markSeen() throws
}

/// Whether our picture goes to the peer of a direct chat, for the contact sheet: nil while we have
/// no picture, since there is then nothing to show or hide. nyx-android's
/// `ContactSecurity.showMyPicture`.
public struct GetContactPictureSharingUseCase: Sendable {
  private let messages: any MessageRepository
  private let users: any UserRepository

  public init(messages: any MessageRepository, users: any UserRepository) {
    self.messages = messages
    self.users = users
  }

  public func callAsFunction(_ conversationId: String) async throws -> Bool? {
    guard let chat = try await messages.getConversationById(conversationId), chat.type == .direct,
      try await users.getCurrentUser()?.hasPicture == true
    else { return nil }
    return chat.shareAvatar
  }
}
