import AVFoundation
public import NyxProtocol

/// The players of this device's video and voice attachments (`docs/protocols/attachments.md`, "On
/// the device"): the data layer builds each one over the item's encrypted file, decrypting as it
/// plays, and holds it until it is closed here or released by the app lock.
///
/// The player is an `AVPlayer` and nothing more: no Now Playing info and no remote commands, so
/// nothing about a voice note or a video reaches the lock screen or a car over Bluetooth. A screen
/// prepares and drives the player it opens, attaches its own layer for a video, and closes it when
/// it leaves. Both calls run on the main actor, which drives the player.
@MainActor
public protocol AttachmentPlaybackRepository: AnyObject {
  /// A player of the item `attachmentId`, a video or a voice note, with its item set and not
  /// started. It reads the item's file only, a video while it is still downloading included
  ///; a voice note plays once it is whole.
  ///
  /// - Throws: when `kind` is neither `AttachmentKind.video` nor `AttachmentKind.voice`.
  func openPlayer(attachmentId: String, kind: AttachmentKind) throws -> AVPlayer

  /// Releases `player`, one `openPlayer(attachmentId:kind:)` built, and forgets it. A player the
  /// app lock already released is left alone.
  func closePlayer(_ player: AVPlayer)
}
