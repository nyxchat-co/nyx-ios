import NyxDomain
import NyxFoundation
import Observation

/// What the contact sheet of a direct chat shows: the contact's verified mark and, once the user
/// opens Advanced, the security code and the verification link.
public struct ContactInfoUiState: Sendable, Equatable {
  /// Nil until it is read, and for a chat that has none (not a direct, active one).
  public var security: ContactSecurity?
  /// The Advanced section is expanded. It starts closed, so the code is never in front of someone
  /// who did not ask for it.
  public var advancedOpen = false
  /// "They match" or "Clear verification" was tapped and its write is running: a second tap waits
  /// for it.
  public var isWriting = false
  /// The nickname is being typed, as `nicknameDraft`.
  public var isEditingNickname = false
  public var nicknameDraft = ""
  /// Whether our picture goes to this contact; nil while we have none to show.
  public var showsMyPicture: Bool?

  public init(security: ContactSecurity? = nil) {
    self.security = security
  }
}

/// The view model of the contact sheet of one direct chat.
///
/// It reads the security of the chat when the sheet opens (`onOpened()`) and after the user
/// confirms that the digits match. It lives as long as the chat's screen, not as long as the
/// sheet, so a chat verified in between, by a link or a `contact-confirm`, shows when the sheet
/// opens again.
@MainActor
@Observable
public final class ContactInfoViewModel: BaseViewModel {
  public private(set) var state = ContactInfoUiState()

  let conversationId: String
  private let getContactSecurity: GetContactSecurityUseCase
  private let confirmDigitsMatch: ConfirmDigitsMatchUseCase
  private let clearVerification: ClearContactVerificationUseCase
  private let setNickname: SetContactNicknameUseCase
  private let getPictureSharing: GetContactPictureSharingUseCase?
  private let setPictureSharing: SetContactPictureSharingUseCase?

  public init(
    conversationId: String, getContactSecurity: GetContactSecurityUseCase,
    confirmDigitsMatch: ConfirmDigitsMatchUseCase,
    clearVerification: ClearContactVerificationUseCase,
    setNickname: SetContactNicknameUseCase,
    getPictureSharing: GetContactPictureSharingUseCase? = nil,
    setPictureSharing: SetContactPictureSharingUseCase? = nil
  ) {
    self.conversationId = conversationId
    self.getContactSecurity = getContactSecurity
    self.confirmDigitsMatch = confirmDigitsMatch
    self.clearVerification = clearVerification
    self.setNickname = setNickname
    self.getPictureSharing = getPictureSharing
    self.setPictureSharing = setPictureSharing
    super.init(logCategory: .contacts)
  }

  /// The sheet was opened: the chat may have been verified since the last time, and Advanced
  /// starts closed.
  public func onOpened() {
    state.advancedOpen = false
    state.isEditingNickname = false
    refresh()
  }

  /// Opens or closes the Advanced section.
  public func onAdvancedToggled() {
    state.advancedOpen.toggle()
  }

  /// The user compared the digits with the contact's and they match.
  public func onDigitsMatch() {
    guard state.security?.verified == false, !state.isWriting else { return }
    state.isWriting = true
    launchWithErrorHandling { [self] in
      defer { state.isWriting = false }
      try await confirmDigitsMatch(conversationId)
      await refresh().value
    }
  }

  /// The user tapped "Clear verification". It acts at once and leaves Advanced open.
  public func onClearVerificationClicked() {
    guard state.security?.verified == true, !state.isWriting else { return }
    state.isWriting = true
    launchWithErrorHandling { [self] in
      defer { state.isWriting = false }
      try await clearVerification(conversationId)
      await refresh().value
    }
  }

  /// The switch "Show my picture to this contact" was flipped.
  public func onShowMyPictureToggled(_ show: Bool) {
    guard state.showsMyPicture != nil, !state.isWriting else { return }
    state.isWriting = true
    launchWithErrorHandling { [self] in
      defer { state.isWriting = false }
      _ = try await setPictureSharing?(conversationId: conversationId, share: show)
      await refresh().value
    }
  }

  /// The pencil beside the name: the field opens on the nickname there is, or empty.
  public func onNicknameEditClicked() {
    state.nicknameDraft = state.security?.nickname ?? ""
    state.isEditingNickname = true
  }

  /// A change of the text in the field, held to the length of a nickname.
  public func onNicknameDraftChanged(_ text: String) {
    state.nicknameDraft = String(text.prefix(AppConstants.Validation.maxNicknameLength))
  }

  public func onNicknameCancelled() {
    state.isEditingNickname = false
  }

  /// Saves the draft; a blank one takes the nickname off.
  public func onNicknameSaved() {
    guard state.isEditingNickname, !state.isWriting else { return }
    writeNickname(state.nicknameDraft)
  }

  /// "Remove nickname": the contact's own name shows again.
  public func onNicknameCleared() {
    guard !state.isWriting else { return }
    writeNickname(nil)
  }

  private func writeNickname(_ nickname: String?) {
    state.isWriting = true
    launchWithErrorHandling { [self] in
      defer { state.isWriting = false }
      try await setNickname(conversationId: conversationId, nickname: nickname)
      state.isEditingNickname = false
      await refresh().value
    }
  }

  @discardableResult
  private func refresh() -> Task<Void, Never> {
    launchWithErrorHandling { [self] in
      state.security = try await getContactSecurity(conversationId)
      state.showsMyPicture = try await getPictureSharing?(conversationId)
    }
  }
}

extension Conversation {
  /// Whether this chat has a contact sheet: a live one-to-one chat with a person.
  public var hasContactInfo: Bool { type == .direct && status == .active }
}
