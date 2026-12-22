import NyxDomain

/// A local check the form can make before anything leaves the device: nyx-android's
/// `StartWhistleValidation`.
public enum StartWhistleValidation: String, Sendable, Hashable, CaseIterable {
  /// Nothing was written.
  case empty = "EMPTY"

  /// Longer than `docs/protocols/whistles.md`, "Handshake messages" allows.
  case tooLong = "TOO_LONG"
}

/// State of the start-a-whistle form.
///
/// The organisation is read out of the verified directory already on the device, so the form can
/// name who the message goes to and refuse to send to one that has stopped accepting. Nothing
/// about the *user* is loaded: this screen never reads the user's profile or anything else that
/// could put a display name into scope (`docs/protocols/whistles.md`, "Handshake messages").
public struct StartWhistleUiState: Sendable, Hashable {
  public var isLoadingOrganization: Bool
  public var organizationName: String
  /// Opener DID of the entry the user actually saw.
  ///
  /// Carried into `OpenWhistleUseCase` as `expectedDid` so the repository can refuse to open when
  /// its own re-fetch returns a different DID (`docs/protocols/whistles.md`, "Signed directory").
  /// Without it, a directory swapped between browsing and sending would silently redirect the
  /// whistle.
  public var organizationDid: String
  public var organizationActive: Bool
  public var loadError: WhistleError?
  public var message: String
  public var isSending: Bool
  public var sendError: WhistleError?
  public var validation: StartWhistleValidation?
  /// The mediator no longer takes this build's messages, so the form cannot send.
  public var updateRequired: Bool

  public init(
    isLoadingOrganization: Bool = true,
    organizationName: String = "",
    organizationDid: String = "",
    organizationActive: Bool = false,
    loadError: WhistleError? = nil,
    message: String = "",
    isSending: Bool = false,
    sendError: WhistleError? = nil,
    validation: StartWhistleValidation? = nil,
    updateRequired: Bool = false
  ) {
    self.isLoadingOrganization = isLoadingOrganization
    self.organizationName = organizationName
    self.organizationDid = organizationDid
    self.organizationActive = organizationActive
    self.loadError = loadError
    self.message = message
    self.isSending = isSending
    self.sendError = sendError
    self.validation = validation
    self.updateRequired = updateRequired
  }

  /// Length of what would actually be sent, in UTF-16 units.
  ///
  /// U+0000 removed, then trimmed (`MessageText.sendable`), because that is how
  /// `OpenWhistleUseCase` measures — a counter reading 16 000 over a message the use case
  /// accepts, or the reverse, is worse than no counter at all. A draft of only U+0000 and
  /// whitespace counts 0 and so cannot be sent.
  public var characterCount: Int { KotlinText.length(MessageText.sendable(message)) }

  public var maxCharacters: Int { OpenWhistleUseCase.maxFirstMessageLength }

  public var isOverLimit: Bool { characterCount > maxCharacters }

  public var showForm: Bool { !isLoadingOrganization && loadError == nil }

  public var showLoadError: Bool { !isLoadingOrganization && loadError != nil }

  public var canSend: Bool {
    showForm && organizationActive && !KotlinText.isBlank(organizationDid) && !isSending
      && characterCount > 0 && !isOverLimit && !updateRequired
  }
}
