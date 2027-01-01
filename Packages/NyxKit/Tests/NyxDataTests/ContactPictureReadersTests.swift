import Foundation
import Testing

/// The picture the user puts on a contact is theirs alone: the files that may read it are named
/// here, so no extension, log or frame to anyone else comes to hold it unnoticed.
struct ContactPictureReadersTests {
  private static let readers = [
    "Packages/NyxKit/Sources/NyxAttachments/View/AttachmentViewStore.swift",
    "Packages/NyxKit/Sources/NyxBackup/ExportScope.swift",
    "Packages/NyxKit/Sources/NyxPersistence/Schema/AppDatabaseSchema.swift",
    "Packages/NyxKit/Sources/NyxPersistence/Stores/ConversationStore+KnownContacts.swift",
    "Packages/NyxKit/Sources/NyxPersistence/Stores/ConversationStore.swift",
    // Carried to the account's own devices in a `picture` item, and to nobody else
    "Packages/NyxKit/Sources/NyxPersistence/Stores/SyncStore.swift",
  ]

  /// Who builds a reference to a picture that is not a contact's: a contact's comes only from
  /// `AttachmentImageRef.contactAvatar`.
  private static let avatarBuilders = [
    "Packages/NyxKit/Sources/NyxPersistence/Stores/AccountStore.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Model/Attachment/Attachment.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Model/Conversation/Conversation.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Model/User/User.swift",
  ]

  @Test("should be read to show, back up and reach our own devices, and built in one place")
  func readAndBuiltInNamedFiles() throws {
    let root = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    var sources: [String: String] = [:]
    for folder in [
      "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources", "Packages/NyxCore/Sources", "App",
      "NotificationService", "ShareExtension",
    ] {
      let url = root.appending(path: folder, directoryHint: .isDirectory)
      let walker = try #require(
        FileManager.default.enumerator(atPath: url.path(percentEncoded: false)))
      for case let relative as String in walker where relative.hasSuffix(".swift") {
        if relative.contains(".build/") { continue }
        sources["\(folder)/\(relative)"] = try String(
          contentsOf: url.appending(path: relative), encoding: .utf8)
      }
    }
    // The scan read the app: a path that moved would otherwise leave it reading nothing
    #expect(sources.count > 300, "the scan read \(sources.count) files")

    let read = sources.filter {
      $0.value.contains("contact_pictures") || $0.value.contains("contactPictureJpeg(")
    }
    // `AvatarMaker().avatar(of:)` makes a picture's bytes, not a reference
    let built = sources.filter { source in
      source.value.split(separator: "\n").contains {
        $0.contains("avatar(of: ") && !$0.contains("AvatarMaker")
      }
    }

    #expect(read.keys.sorted() == Self.readers)
    #expect(built.keys.sorted() == Self.avatarBuilders)
  }
}
