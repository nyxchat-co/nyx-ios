import Foundation
import NyxFoundation
import NyxProtocol

/// Takes a contact's one-time word code and sends the invite, with no screen: a fresh receive DID,
/// the take, a PENDING conversation and the INVITE. The main device runs it for a linked device
/// that entered the code (`ask` with `take-code`, navia's `docs/protocol.md`, 7.7). One attempt: a
/// code that did not go through is not resumed, the person enters it again.
public struct RequestWithCodeUseCase: Sendable {
  private let wordCode: WordCode
  private let endpoint: GetMediatorServiceEndpointUseCase
  private let generateDid: GeneratePairwiseDidUseCase
  private let mediatorDid: String
  private let sendAuth: SendAuthMessageUseCase
  private let take: TakeInviteCodeUseCase
  private let createConversation: CreateConversationUseCase
  private let deleteConversation: @Sendable (String) async -> Void
  private let sendInvite: SendInviteMessageUseCase
  private let now: @Sendable () -> Int64
  private let newId: @Sendable () -> String

  public init(
    wordCode: WordCode, endpoint: GetMediatorServiceEndpointUseCase,
    generateDid: GeneratePairwiseDidUseCase, mediatorDid: String,
    sendAuth: SendAuthMessageUseCase, take: TakeInviteCodeUseCase,
    createConversation: CreateConversationUseCase,
    deleteConversation: @escaping @Sendable (String) async -> Void,
    sendInvite: SendInviteMessageUseCase,
    now: @escaping @Sendable () -> Int64 = {
      Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))
    },
    newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
  ) {
    self.wordCode = wordCode
    self.endpoint = endpoint
    self.generateDid = generateDid
    self.mediatorDid = mediatorDid
    self.sendAuth = sendAuth
    self.take = take
    self.createConversation = createConversation
    self.deleteConversation = deleteConversation
    self.sendInvite = sendInvite
    self.now = now
    self.newId = newId
  }

  /// The id of the PENDING conversation, or nil when the code is no code, was refused or the
  /// invite did not leave.
  public func callAsFunction(_ text: String, ownName: String) async -> String? {
    guard case .valid(var code) = wordCode.parse(text) else { return nil }
    defer { code.wipeBytes() }
    guard let serviceEndpoint = endpoint() else { return nil }
    guard
      case .success(let myDid) = await generateDid(
        serviceEndpoint: serviceEndpoint, routingKeys: [mediatorDid])
    else { return nil }
    do {
      guard case .success = try await sendAuth.advertise(myDid: myDid) else {
        return await withdrawn(myDid)
      }
      let taken = await take(code: code, via: myDid, claim: TakeInviteCodeUseCase.newClaim())
      guard case .taken(let ownerDid, let nonce, let keys, let kem) = taken else {
        return await withdrawn(myDid)
      }
      let pending = Conversation.pendingDirect(
        id: newId(), peerDid: ownerDid, myDid: myDid, myName: ownName, contactName: "",
        now: now())
      guard case .success = try await createConversation(pending) else {
        return await withdrawn(myDid)
      }
      let sent = try await sendInvite(
        myDid: myDid, contactDid: ownerDid, nonce: nonce, contactName: ownName, keys: keys,
        kem: kem)
      if case .failure(let failure) = sent, !(failure is SendUnconfirmedError) {
        await deleteConversation(pending.id)
        return await withdrawn(myDid)
      }
      return pending.id
    } catch {
      return await withdrawn(myDid)
    }
  }

  private func withdrawn(_ did: String) async -> String? {
    await take.withdraw(did)
    return nil
  }
}

extension Conversation {
  /// The PENDING DIRECT conversation for a contact whose DID we hold: their DID as the peer, and
  /// `myDid`, our pairwise DID for them, as the current user. Listed as waiting until the accept.
  public static func pendingDirect(
    id: String, peerDid: String, myDid: String, myName: String, contactName: String, now: Int64
  ) -> Conversation {
    Conversation(
      id: id,
      // A direct conversation has no name.
      name: nil,
      participants: [
        Participant(
          userId: peerDid, displayName: contactName, avatarUrl: nil, role: .member, joinedAt: now,
          isCurrentUser: false),
        Participant(
          userId: myDid, displayName: myName, avatarUrl: nil, role: .member, joinedAt: now,
          isCurrentUser: true),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: now, updatedAt: now,
      type: .direct, status: .pending, avatarUrl: nil)
  }
}
