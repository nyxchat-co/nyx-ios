import FeatureAttachmentViewer

/// The screens' routes: nyx-android's `Destinations`.
///
/// A route is a string, as on Android: a destination without arguments is its name, one with
/// arguments a pattern (`chat/{conversationId}?messageId={messageId}`) that a concrete route
/// (`chat/c1`) fills. The router keeps the concrete routes on its back stack and matches them to
/// their patterns, as Navigation Compose matches a route to its destination.
public enum Destinations {
  public static let welcome = "welcome"
  public static let pinCodeSetUp = "pin_code_set_up"
  /// Onboarding, after the PIN: Dark, Light or System.
  public static let appearanceSetup = "appearance_setup"
  /// Onboarding, after the PIN: the first choice of a privacy level.
  public static let privacyLevelSetup = "privacy_level_setup"
  public static let biometrics = "biometrics"
  public static let aboutYou = "about_you"
  public static let login = "login"
  public static let home = "home"
  public static let chat = "chat"
  public static let newContact = "new_contact"
  public static let groupMembers = "group_members"
  /// Whistles: the signed organisation directory a source picks from.
  public static let orgDirectory = "org_directory"
  /// Whistles: everything the directory publishes about one organisation.
  public static let orgDetail = "org_detail"
  /// Whistles: the anonymity notice and the first message.
  public static let startWhistle = "start_whistle"
  /// Settings, Security, Change PIN. Reached only from an unlocked session.
  public static let changePin = "change_pin"
  /// Settings, Security, Duress PIN. Reached only from an unlocked session.
  public static let duressPin = "duress_pin"
  /// Settings, Security, Presence check. Reached only from an unlocked session.
  public static let presence = "presence"
  /// Settings, Delete account. Reached only from an unlocked session.
  public static let deleteAccount = "delete_account"
  /// The paywall and the subscription of the person. Reached only from an unlocked session.
  public static let subscription = "subscription"
  /// The last step of setup: the paywall before Home. A root, never kept across a lock.
  public static let setupSubscription = "setup_subscription"
  /// Subscription, Family codes. Reached only from an unlocked session.
  public static let familyCodes = "family_slots"
  /// Settings, Security, Secret code. Reached only from an unlocked session.
  public static let hiddenCode = "hidden_code"
  /// The hidden chats, opened from the chat-list search by the secret code. Shown only while the
  /// code has revealed them.
  public static let hiddenChats = "hidden_chats"
  /// The archived direct chats and groups, opened from the row under the chat list.
  public static let archivedChats = "archived_chats"
  /// The archived whistles, opened from the row under the Whistles list.
  public static let archivedWhistles = "archived_whistles"
  /// Settings, Advanced, Tor. Also reached from the "Connection settings" action of a whistle chat
  /// that waits for Tor.
  public static let torSettings = "tor_settings"
  /// Settings, Privacy, Privacy level, Advanced: the bridge lines and Reset Tor.
  public static let torAdvanced = "tor_advanced"
  /// An image or a video of a chat, full screen (`docs/protocols/attachments.md`, "On the device").
  public static let attachmentViewer = "attachment_viewer"
  /// Settings, Backup and transfer, Create backup file.
  public static let backupCreate = "backup_create"
  /// Settings, Backup and transfer, Transfer to a new phone (the old phone's side).
  public static let transferSend = "transfer_send"
  /// Onboarding, after the PIN: restore from a backup file.
  public static let restoreFile = "restore_file"
  /// Onboarding, after the PIN: receive a transfer from the old phone.
  public static let restoreTransfer = "restore_transfer"
  /// Onboarding, after the PIN: this phone shows the code its main device scans.
  public static let linkJoin = "link_join"
  /// Settings, Linked devices: the devices of this account, and the scanner that adds one.
  public static let linkedDevices = "linked_devices"
  /// "Share to": the conversations a share from another app can go into.
  public static let shareTarget = "share_target"
  /// Settings, Storage: what Nyx keeps on this phone and how to free it.
  public static let storage = "storage"
  /// Settings, About, Licences: the notices of the third-party code the app ships.
  public static let licences = "licences"
  /// Settings, About, Send diagnostics: the log's lines and the one report made of them.
  public static let diagnostics = "diagnostics"
  /// Settings, Storage, one chat.
  public static let storageChat = "storage_chat"
  /// A conversation's media, links and files, from its chat menu.
  public static let conversationMedia = "conversation_media"
  /// The calls with one contact, opened from a row of the Calls tab.
  public static let callInfo = "call_info"

  public static func chatRoute(_ conversationId: String) -> String { "\(chat)/\(conversationId)" }

  /// The storage of one chat, addressed by its conversation id.
  public static func storageChatRoute(_ conversationId: String) -> String {
    "\(storageChat)/\(conversationId)"
  }

  /// The calls with one contact, addressed by the conversation id.
  public static func callInfoRoute(_ conversationId: String) -> String {
    "\(callInfo)/\(conversationId)"
  }

  /// The media screen of one conversation, addressed by its conversation id.
  public static func conversationMediaRoute(_ conversationId: String) -> String {
    "\(conversationMedia)/\(conversationId)"
  }

  /// The viewer of one attachment item, addressed by its conversation and its local item id.
  public static func attachmentViewerRoute(
    conversationId: String, attachmentId: String, origin: AttachmentViewerOrigin
  ) -> String {
    "\(attachmentViewer)/\(conversationId)/\(attachmentId)?origin=\(origin.rawValue)"
  }

  /// The chat, scrolled to one message (from a search result).
  public static func chatRouteWithMessage(conversationId: String, messageId: String) -> String {
    "\(chat)/\(conversationId)?messageId=\(messageId)"
  }

  /// The member picker of a group. The group id doubles as the group conversation id. With
  /// `sameMembersAs`, another group, our contacts among its members are picked already.
  public static func groupMembersRoute(_ groupId: String, sameMembersAs: String? = nil) -> String {
    "\(groupMembers)/\(groupId)" + (sameMembersAs.map { "?\(sameMembersArgument)=\($0)" } ?? "")
  }

  /// One organisation of the signed directory, addressed by its directory id.
  public static func orgDetailRoute(_ orgId: String) -> String { "\(orgDetail)/\(orgId)" }

  /// The form that opens a whistle to the organisation with this directory id.
  public static func startWhistleRoute(_ orgId: String) -> String { "\(startWhistle)/\(orgId)" }

  public static let chatRouteWithMessagePattern = "\(chat)/{conversationId}?messageId={messageId}"
  public static let sameMembersArgument = "sameMembersAs"
  public static let groupMembersRoutePattern =
    "\(groupMembers)/{groupId}?\(sameMembersArgument)={\(sameMembersArgument)}"
  public static let orgDetailRoutePattern = "\(orgDetail)/{orgId}"
  public static let startWhistleRoutePattern = "\(startWhistle)/{orgId}"
  public static let storageChatRoutePattern = "\(storageChat)/{conversationId}"
  public static let conversationMediaRoutePattern = "\(conversationMedia)/{conversationId}"
  public static let callInfoRoutePattern = "\(callInfo)/{conversationId}"
  public static let attachmentViewerRoutePattern =
    "\(attachmentViewer)/{conversationId}/{attachmentId}?origin={origin}"

  /// The routes the app lock and the PIN keep at the bottom of the stack.
  /// A `PopUpTo` never pops past one.
  static let gateRoutes: Set<String> = [login, welcome]

  /// The destinations the user reaches only after finishing setup and unlocking the app: Android's
  /// `POST_ONBOARDING_ROUTES`. The group invite modal, which a background event raises, shows over
  /// these only, so it never interrupts onboarding.
  static let postOnboardingRoutes: Set<String> = [
    home,
    chatRouteWithMessagePattern,
    newContact,
    groupMembersRoutePattern,
    changePin,
    duressPin,
    presence,
    deleteAccount,
    subscription,
    familyCodes,
    hiddenCode,
    hiddenChats,
    archivedChats,
    archivedWhistles,
    torSettings,
    torAdvanced,
    orgDirectory,
    orgDetailRoutePattern,
    startWhistleRoutePattern,
    attachmentViewerRoutePattern,
    backupCreate,
    transferSend,
    linkedDevices,
    shareTarget,
    storage,
    licences,
    diagnostics,
    storageChatRoutePattern,
    conversationMediaRoutePattern,
    callInfoRoutePattern,
  ]
}

/// One destination of the navigation graph, with the arguments a concrete route gives it: the
/// destination Navigation Compose resolves a route to in `MainNavigation`'s `NavHost`.
public enum AppDestination: Hashable, Sendable {
  case welcome
  case pinCodeSetUp
  case privacyLevelSetup
  case appearanceSetup
  case biometrics
  case aboutYou
  case login
  case home
  /// The chat composable's route takes an optional `messageId`, so a plain chat route lands here
  /// too, with no message.
  case chat(conversationId: String, messageId: String?)
  case newContact
  case changePin
  case duressPin
  case presence
  case deleteAccount
  case subscription
  case setupSubscription
  case familyCodes
  case hiddenCode
  case hiddenChats
  case archivedChats
  case archivedWhistles
  case torSettings
  case torAdvanced
  case backupCreate
  case transferSend
  case restoreFile
  case restoreTransfer
  case linkJoin
  case linkedDevices
  case shareTarget
  case groupMembers(groupId: String, sameMembersAs: String? = nil)
  case orgDirectory
  case orgDetail(orgId: String)
  case startWhistle(orgId: String)
  case attachmentViewer(
    conversationId: String, attachmentId: String, origin: AttachmentViewerOrigin)
  case storage
  case licences
  case diagnostics
  case storageChat(conversationId: String)
  case conversationMedia(conversationId: String)
  case callInfo(conversationId: String)

  /// The destination `route` names, or nil for a route of no destination, which Navigation
  /// Compose refuses with an `IllegalArgumentException`.
  public init?(route: String) {
    switch route {
    case Destinations.welcome: self = .welcome
    case Destinations.pinCodeSetUp: self = .pinCodeSetUp
    case Destinations.privacyLevelSetup: self = .privacyLevelSetup
    case Destinations.appearanceSetup: self = .appearanceSetup
    case Destinations.biometrics: self = .biometrics
    case Destinations.aboutYou: self = .aboutYou
    case Destinations.login: self = .login
    case Destinations.home: self = .home
    case Destinations.newContact: self = .newContact
    case Destinations.changePin: self = .changePin
    case Destinations.duressPin: self = .duressPin
    case Destinations.presence: self = .presence
    case Destinations.deleteAccount: self = .deleteAccount
    case Destinations.subscription: self = .subscription
    case Destinations.setupSubscription: self = .setupSubscription
    case Destinations.familyCodes: self = .familyCodes
    case Destinations.hiddenCode: self = .hiddenCode
    case Destinations.hiddenChats: self = .hiddenChats
    case Destinations.archivedChats: self = .archivedChats
    case Destinations.archivedWhistles: self = .archivedWhistles
    case Destinations.torSettings: self = .torSettings
    case Destinations.torAdvanced: self = .torAdvanced
    case Destinations.backupCreate: self = .backupCreate
    case Destinations.transferSend: self = .transferSend
    case Destinations.restoreFile: self = .restoreFile
    case Destinations.restoreTransfer: self = .restoreTransfer
    case Destinations.linkJoin: self = .linkJoin
    case Destinations.linkedDevices: self = .linkedDevices
    case Destinations.shareTarget: self = .shareTarget
    case Destinations.orgDirectory: self = .orgDirectory
    case Destinations.storage: self = .storage
    case Destinations.licences: self = .licences
    case Destinations.diagnostics: self = .diagnostics
    default:
      guard let destination = Self.withArguments(route) else { return nil }
      self = destination
    }
  }

  /// The pattern of this destination: the `route` of its `composable` in `MainNavigation`.
  public var pattern: String {
    switch self {
    case .welcome: Destinations.welcome
    case .pinCodeSetUp: Destinations.pinCodeSetUp
    case .privacyLevelSetup: Destinations.privacyLevelSetup
    case .appearanceSetup: Destinations.appearanceSetup
    case .biometrics: Destinations.biometrics
    case .aboutYou: Destinations.aboutYou
    case .login: Destinations.login
    case .home: Destinations.home
    case .chat: Destinations.chatRouteWithMessagePattern
    case .newContact: Destinations.newContact
    case .changePin: Destinations.changePin
    case .duressPin: Destinations.duressPin
    case .presence: Destinations.presence
    case .deleteAccount: Destinations.deleteAccount
    case .subscription: Destinations.subscription
    case .setupSubscription: Destinations.setupSubscription
    case .familyCodes: Destinations.familyCodes
    case .hiddenCode: Destinations.hiddenCode
    case .hiddenChats: Destinations.hiddenChats
    case .archivedChats: Destinations.archivedChats
    case .archivedWhistles: Destinations.archivedWhistles
    case .torSettings: Destinations.torSettings
    case .torAdvanced: Destinations.torAdvanced
    case .backupCreate: Destinations.backupCreate
    case .transferSend: Destinations.transferSend
    case .restoreFile: Destinations.restoreFile
    case .restoreTransfer: Destinations.restoreTransfer
    case .linkJoin: Destinations.linkJoin
    case .linkedDevices: Destinations.linkedDevices
    case .shareTarget: Destinations.shareTarget
    case .groupMembers: Destinations.groupMembersRoutePattern
    case .orgDirectory: Destinations.orgDirectory
    case .orgDetail: Destinations.orgDetailRoutePattern
    case .startWhistle: Destinations.startWhistleRoutePattern
    case .attachmentViewer: Destinations.attachmentViewerRoutePattern
    case .storage: Destinations.storage
    case .licences: Destinations.licences
    case .diagnostics: Destinations.diagnostics
    case .storageChat: Destinations.storageChatRoutePattern
    case .conversationMedia: Destinations.conversationMediaRoutePattern
    case .callInfo: Destinations.callInfoRoutePattern
    }
  }

  private static func withArguments(_ route: String) -> AppDestination? {
    let (path, query) = split(route)
    let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard let head = segments.first, segments.dropFirst().allSatisfy({ !$0.isEmpty }) else {
      return nil
    }
    switch (head, segments.count) {
    case (Destinations.chat, 2):
      let messageId = query["messageId"]
      return .chat(conversationId: segments[1], messageId: messageId)
    case (Destinations.groupMembers, 2):
      return .groupMembers(
        groupId: segments[1], sameMembersAs: query[Destinations.sameMembersArgument])
    case (Destinations.orgDetail, 2) where query.isEmpty:
      return .orgDetail(orgId: segments[1])
    case (Destinations.startWhistle, 2) where query.isEmpty:
      return .startWhistle(orgId: segments[1])
    case (Destinations.storageChat, 2) where query.isEmpty:
      return .storageChat(conversationId: segments[1])
    case (Destinations.conversationMedia, 2) where query.isEmpty:
      return .conversationMedia(conversationId: segments[1])
    case (Destinations.callInfo, 2) where query.isEmpty:
      return .callInfo(conversationId: segments[1])
    case (Destinations.attachmentViewer, 3):
      guard query.count == 1, let origin = query["origin"].flatMap(AttachmentViewerOrigin.init)
      else { return nil }
      return .attachmentViewer(
        conversationId: segments[1], attachmentId: segments[2], origin: origin)
    default:
      return nil
    }
  }

  /// The path of `route` and the arguments of its query.
  private static func split(_ route: String) -> (path: String, query: [String: String]) {
    guard let mark = route.firstIndex(of: "?") else { return (route, [:]) }
    var query: [String: String] = [:]
    for pair in route[route.index(after: mark)...].split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, !parts[1].isEmpty else { continue }
      query[String(parts[0])] = String(parts[1])
    }
    return (String(route[..<mark]), query)
  }
}
