import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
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
  /// The text of the name field: the nickname, else the contact's own name.
  public var nicknameDraft = ""
  /// A picked photo is being made into the contact's picture and stored: a second pick waits.
  public var isMakingPicture = false
  /// The picked photo could not be made into a picture, or not stored.
  public var pictureFailed = false
  /// Whether our picture goes to this contact; nil while we have none to show.
  public var showsMyPicture: Bool?

  public init(security: ContactSecurity? = nil) {
    self.security = security
  }
}

/// The view model of the contact sheet of one direct chat.
///
/// It reads the security of the chat when the sheet opens (`onOpened()`) and after each change the
/// user makes. There is no Save: the name is stored on Done, on leaving the field and on closing,
/// the picture when it is picked. It lives as long as the chat's screen, not as long as the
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
  private let setPicture: SetContactPictureUseCase
  private let makeAvatar: AvatarMaking
  /// The last write of the name, which the next one waits for.
  private var nameWrite: Task<Void, Never>?
  /// A picked photo is being made into the picture and stored.
  private var isStoringPicture = false
  private let getPictureSharing: GetContactPictureSharingUseCase?
  private let setPictureSharing: SetContactPictureSharingUseCase?

  public init(
    conversationId: String, getContactSecurity: GetContactSecurityUseCase,
    confirmDigitsMatch: ConfirmDigitsMatchUseCase,
    clearVerification: ClearContactVerificationUseCase,
    setNickname: SetContactNicknameUseCase,
    setPicture: SetContactPictureUseCase,
    makeAvatar: @escaping AvatarMaking,
    getPictureSharing: GetContactPictureSharingUseCase? = nil,
    setPictureSharing: SetContactPictureSharingUseCase? = nil
  ) {
    self.conversationId = conversationId
    self.getContactSecurity = getContactSecurity
    self.confirmDigitsMatch = confirmDigitsMatch
    self.clearVerification = clearVerification
    self.setNickname = setNickname
    self.setPicture = setPicture
    self.makeAvatar = makeAvatar
    self.getPictureSharing = getPictureSharing
    self.setPictureSharing = setPictureSharing
    super.init(logCategory: .contacts)
  }

  /// The sheet was opened: the chat may have been verified since the last time, and Advanced
  /// starts closed.
  public func onOpened() {
    state.advancedOpen = false
    state.pictureFailed = false
    if let security = state.security { state.nicknameDraft = Self.shownName(security) }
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

  /// A change of the text in the field, held to the length of a nickname.
  public func onNicknameDraftChanged(_ text: String) {
    state.nicknameDraft = String(text.prefix(AppConstants.Validation.maxNicknameLength))
  }

  /// Done, leaving the field, leaving the app or closing the sheet: the text is stored as the
  /// nickname, and a blank one or the contact's own name as none. Text that changes nothing writes
  /// nothing.
  public func onNicknameSaved() {
    guard var security = state.security else { return }
    let typed = Self.asStored(state.nicknameDraft)
    // Their name can be longer than a nickname may be, so it is compared as it would be stored
    let nickname = typed.isEmpty || typed == Self.asStored(security.theirName) ? nil : typed
    state.nicknameDraft = nickname ?? security.theirName
    guard nickname != security.nickname else { return }
    security.nickname = nickname
    security.contactName = nickname ?? security.theirName
    state.security = security
    writeNickname(nickname)
  }

  /// "Remove nickname": the contact's own name shows again.
  public func onNicknameCleared() {
    guard let security = state.security else { return }
    state.nicknameDraft = security.theirName
    onNicknameSaved()
  }

  /// A photo was picked and is being loaded, which can take as long as a download from iCloud.
  public func onPictureLoading() {
    state.isMakingPicture = true
    state.pictureFailed = false
  }

  /// The photo that was picked could not be loaded.
  public func onPictureLoadFailed() {
    state.isMakingPicture = false
    state.pictureFailed = true
  }

  /// The picked photo's bytes: they are made into a picture and stored at once.
  public func onPicturePicked(_ photo: Data) {
    guard !isStoringPicture else { return }
    isStoringPicture = true
    state.isMakingPicture = true
    state.pictureFailed = false
    // Not a job of this view model: a chat left meanwhile must not drop what was picked
    Task { [self] in
      defer {
        isStoringPicture = false
        state.isMakingPicture = false
      }
      guard let jpeg = await makeAvatar(photo) else {
        state.pictureFailed = true
        return
      }
      await writePicture(jpeg)
    }
  }

  /// "Remove picture": the contact's own picture, or their initials, show again.
  public func onPictureRemoved() {
    guard !state.isMakingPicture else { return }
    state.isMakingPicture = true
    state.pictureFailed = false
    Task { [self] in
      defer { state.isMakingPicture = false }
      await writePicture(nil)
    }
  }

  private func writePicture(_ jpeg: Data?) async {
    do {
      try await setPicture(conversationId: conversationId, jpeg: jpeg)
      await refresh().value
    } catch {
      state.pictureFailed = true
      log.warning("A contact picture could not be stored: \(errorTypeName(error))")
    }
  }

  private func writeNickname(_ nickname: String?) {
    let previous = nameWrite
    // Not a job of this view model: the sheet can go after the chat has, with the name unsaved
    nameWrite = Task { [self] in
      await previous?.value
      do {
        try await setNickname(conversationId: conversationId, nickname: nickname)
      } catch {
        log.warning("A nickname could not be stored: \(errorTypeName(error))")
        // The sheet shows what is stored again
        await refresh().value
      }
    }
  }

  /// A name as `ContactRepository.setNickname` keeps it: trimmed, and cut to the length of a
  /// nickname.
  private static func asStored(_ name: String) -> String {
    KotlinText.trim(
      AndroidText.prefix(
        KotlinText.trim(name), utf16Units: AppConstants.Validation.maxNicknameLength))
  }

  private static func shownName(_ security: ContactSecurity) -> String {
    security.nickname ?? security.theirName
  }

  @discardableResult
  private func refresh() -> Task<Void, Never> {
    launchWithErrorHandling { [self] in
      let read = try await getContactSecurity(conversationId)
      // A name being typed is not overwritten by what is stored
      let isUntouched = state.security.map { state.nicknameDraft == Self.shownName($0) } ?? true
      state.security = read
      if isUntouched { state.nicknameDraft = read.map(Self.shownName) ?? "" }
      state.showsMyPicture = try await getPictureSharing?(conversationId)
    }
  }
}

extension Conversation {
  /// Whether this chat has a contact sheet: a live one-to-one chat with a person.
  public var hasContactInfo: Bool { type == .direct && status == .active }
}
