import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// What the main device does for a linked device that asks it to make a root (navia's
/// `docs/protocol.md`, 7.7, `ask`): its own use cases, unchanged. `take-code` runs the
/// one-time code request without its screen (`RequestWithCodeUseCase`), or, when its `code` is the
/// text of a contact's QR code or invite link, the scan without its modal (`RequestWithScanUseCase`).
public struct AccountRootOps: RootOps {
  private let invites: any InviteRepository
  private let users: any UserRepository
  private let createGroupUseCase: CreateGroupUseCase
  private let sendInvite: SendGroupInviteUseCase
  private let acceptInvite: AcceptGroupInviteUseCase
  private let messages: any MessageRepository
  private let requestWithCode: RequestWithCodeUseCase
  private let requestWithScan: RequestWithScanUseCase?
  private let historyServer: HistoryServer
  private let spread: @Sendable ([String]) async -> Void
  private let releaseLists: @Sendable (_ conversationId: String) async throws -> [String]
  private let ourGroupDid: @Sendable (_ groupId: String) async throws -> String?
  private let isOnMailbox: @Sendable (_ did: String) async -> Bool
  private let log = NyxLog(.chat)

  public init(
    invites: any InviteRepository, users: any UserRepository, createGroup: CreateGroupUseCase,
    sendInvite: SendGroupInviteUseCase, acceptInvite: AcceptGroupInviteUseCase,
    messages: any MessageRepository, requestWithCode: RequestWithCodeUseCase,
    requestWithScan: RequestWithScanUseCase? = nil, historyServer: HistoryServer,
    spread: @escaping @Sendable ([String]) async -> Void,
    releaseLists: @escaping @Sendable (String) async throws -> [String],
    ourGroupDid: @escaping @Sendable (String) async throws -> String?,
    isOnMailbox: @escaping @Sendable (String) async -> Bool
  ) {
    self.releaseLists = releaseLists
    self.ourGroupDid = ourGroupDid
    self.isOnMailbox = isOnMailbox
    self.spread = spread
    self.requestWithScan = requestWithScan
    self.invites = invites
    self.users = users
    self.createGroupUseCase = createGroup
    self.sendInvite = sendInvite
    self.acceptInvite = acceptInvite
    self.messages = messages
    self.requestWithCode = requestWithCode
    self.historyServer = historyServer
  }

  public func showCode() async -> String? {
    let name = (try? await users.getCurrentUser())?.displayName ?? ""
    guard case .success(let code) = await invites.generateInviteLink(contactName: name) else {
      return nil
    }
    return code
  }

  /// A contact's QR code or invite link starts a scan of it; anything else is read as a word code.
  public func takeCode(_ code: String) async -> TakeCodeOutcome {
    guard let name = (try? await users.getCurrentUser())?.displayName else { return .failed }
    let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
    if let qr = InviteLinkCodec.decode(text) ?? (text.hasPrefix("{") ? text : nil) {
      return await requestWithScan?(qr, ownName: name) ?? .failed
    }
    return await requestWithCode(code, ownName: name).map(TakeCodeOutcome.sent) ?? .failed
  }

  public func history() async -> String? { await historyServer.open() }

  public func staysOffMain(conversationId: String) async -> Bool {
    do {
      var ours = try await ourGroupDid(conversationId)
      if ours == nil {
        ours = try await messages.getConversationById(conversationId)?
          .participants.first(where: \.isCurrentUser)?.userId
      }
      guard let ours else { return false }
      return await isOnMailbox(ours)
    } catch {
      // A chat that cannot be read may be on a mailbox
      return true
    }
  }

  public func announce(conversationId: String) async throws -> [String] {
    try await releaseLists(conversationId)
  }

  public func createGroup(name: String, members: [String]) async -> String? {
    guard case .success(let group) = await createGroupUseCase(groupName: name) else { return nil }
    _ = await inviteToGroup(group.id, members: members)
    return group.id
  }

  public func inviteToGroup(_ groupId: String, members: [String]) async -> Bool {
    await storeAndSpread(groupId, members: members)
    var all = true
    for member in members {
      let result: AppResult<GroupInvite>
      do {
        // Whom the picker does not list here is answered as a stranger, so a request finds out no
        // hidden chat
        if let chat = try await messages.findConversationByParticipantDid(member),
          Self.listed(chat)
        {
          result = await sendInvite(
            groupId: groupId, contactPairwiseDid: member, contactName: chat.name ?? "")
        } else {
          result = .error(GroupFailure.noDirectChat.appError)
        }
      } catch {
        result = .error(error.toAppError())
      }
      // A member already, or an invite that went a moment ago: nothing is missing
      guard case .error(let error) = result, !result.isNothingToSend else { continue }
      log.warning(
        "A group invite a linked device asked for was not sent: \(errorTypeName(error))")
      all = false
    }
    return all
  }

  /// Whether the invite picker offers `chat`.
  private static func listed(_ chat: Conversation) -> Bool {
    chat.type == .direct && chat.status == .active && !chat.isHidden
  }

  /// A round to several chats is stored whole before its first invite, and their mailboxes are
  /// told of, as the invite picker does it.
  private func storeAndSpread(_ groupId: String, members: [String]) async {
    var round: [(contactPairwiseDid: String, contactName: String)] = []
    var chats: [String] = []
    for member in members {
      guard let chat = try? await messages.findConversationByParticipantDid(member),
        Self.listed(chat)
      else { continue }
      round.append((member, chat.name ?? ""))
      chats.append(chat.id)
    }
    if chats.count < 2 { return }
    await sendInvite.queue(groupId: groupId, invites: round)
    await spread(chats)
  }

  public func acceptGroup(inviteId: String, groupId: String?, inviterGroupDid: String?) async
    -> Bool
  {
    var own = inviteId
    // The row of an invite is each device's own: what both hold is the group and the inviter
    if let groupId, let inviterGroupDid {
      do {
        switch try await acceptInvite.invite(to: groupId, from: inviterGroupDid) {
        case .invite(let id): own = id
        case .member: return true
        case .unknown: break
        }
      } catch {
        log.warning("The invite a linked device named could not be read: \(errorTypeName(error))")
        return false
      }
    }
    guard let result = try? await acceptInvite(inviteId: own), case .success = result else {
      return false
    }
    return true
  }
}
