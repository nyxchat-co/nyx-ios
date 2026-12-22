import Foundation
import NyxFoundation
import NyxProtocol

/// Takes the invite QR code a linked device scanned and sends the INVITE, with no screen: the check
/// of the code, a look for a chat with its owner, a fresh receive DID, the AUTH, a PENDING chat
/// named as the code names the contact, and the INVITE. The main device runs it, because a linked
/// device holds no root key and cannot make a root (`ask` with `take-code`, navia's
/// `docs/protocol.md`, 7.7). Nobody is asked to name the contact. One attempt: a code that did not
/// go through is scanned again.
public struct RequestWithScanUseCase: Sendable {
  private let validate: any UseCase<String, ValidateConnectionCodeUseCase.Result>
  private let endpoint: GetMediatorServiceEndpointUseCase
  private let generateDid: GeneratePairwiseDidUseCase
  private let mediatorDid: String
  private let sendAuth: SendAuthMessageUseCase
  private let recognise: RecogniseCodeUseCase
  private let prepareVerification: PrepareScanVerificationUseCase
  private let take: TakeInviteCodeUseCase
  private let createConversation: CreateConversationUseCase
  private let deleteConversation: @Sendable (String) async -> Void
  private let sendInvite: SendInviteMessageUseCase
  private let now: @Sendable () -> Int64
  private let newId: @Sendable () -> String

  public init(
    validate: any UseCase<String, ValidateConnectionCodeUseCase.Result>,
    endpoint: GetMediatorServiceEndpointUseCase, generateDid: GeneratePairwiseDidUseCase,
    mediatorDid: String, sendAuth: SendAuthMessageUseCase, recognise: RecogniseCodeUseCase,
    prepareVerification: PrepareScanVerificationUseCase, take: TakeInviteCodeUseCase,
    createConversation: CreateConversationUseCase,
    deleteConversation: @escaping @Sendable (String) async -> Void,
    sendInvite: SendInviteMessageUseCase,
    now: @escaping @Sendable () -> Int64 = {
      Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))
    },
    newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
  ) {
    self.validate = validate
    self.endpoint = endpoint
    self.generateDid = generateDid
    self.mediatorDid = mediatorDid
    self.sendAuth = sendAuth
    self.recognise = recognise
    self.prepareVerification = prepareVerification
    self.take = take
    self.createConversation = createConversation
    self.deleteConversation = deleteConversation
    self.sendInvite = sendInvite
    self.now = now
    self.newId = newId
  }

  /// The PENDING chat, or why there is none: `invalid` for text that is no contact's code, `known`
  /// for a code of a contact this device has a chat with (nothing is sent), `failed` for a step
  /// that failed or an invite that did not leave.
  public func callAsFunction(_ qr: String, ownName: String) async -> TakeCodeOutcome {
    guard case .success(isValid: true) = try? await validate(qr),
      let payload = try? InviteQrPayload(parsing: qr),
      let ownerDid = try? payload.getString("did"), let nonce = try? payload.getString("nonce"),
      let keys = try? payload.getKeys()
    else { return .invalid }
    guard let serviceEndpoint = endpoint() else { return .failed }
    let contactName = payload.optString("name")
    guard
      case .success(let myDid) = await generateDid(
        serviceEndpoint: serviceEndpoint, routingKeys: [mediatorDid])
    else { return .failed }
    do {
      if try await recognise(codeDid: ownerDid, nonce: nonce, via: myDid) != nil {
        await take.withdraw(myDid)
        return .known
      }
      guard case .success = try await sendAuth(myDid: myDid, contactDid: ownerDid) else {
        return await withdrawn(myDid)
      }
      let pending = Conversation.pendingDirect(
        id: newId(), peerDid: ownerDid, myDid: myDid, myName: ownName, contactName: contactName,
        now: now())
      guard case .success = try await createConversation(pending) else {
        return await withdrawn(myDid)
      }
      try await prepareVerification(conversationId: pending.id, intake: .link, nonce: nonce)
      let sent = try await sendInvite(
        myDid: myDid, contactDid: ownerDid, nonce: nonce, contactName: ownName, keys: keys)
      if case .failure(let failure) = sent, !(failure is SendUnconfirmedError) {
        await deleteConversation(pending.id)
        return await withdrawn(myDid)
      }
      return .sent(pending.id)
    } catch {
      return await withdrawn(myDid)
    }
  }

  private func withdrawn(_ did: String) async -> TakeCodeOutcome {
    await take.withdraw(did)
    return .failed
  }
}
