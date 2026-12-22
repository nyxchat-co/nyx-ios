import AVFoundation
import NyxDomain
import NyxProtocol

/// The playback port over `AttachmentPlayerFactory` and the `AttachmentPlayers` registry
/// (`docs/protocols/attachments.md`, "On the device"): every player a screen opens is one the
/// factory built over the item's encrypted file and the registry holds, so the app lock releases it
/// with the rest.
@MainActor
public final class AttachmentPlaybackRepositoryImpl: AttachmentPlaybackRepository {
  private let factory: AttachmentPlayerFactory
  private let players: AttachmentPlayers

  public init(factory: AttachmentPlayerFactory, players: AttachmentPlayers) {
    self.factory = factory
    self.players = players
  }

  public func openPlayer(attachmentId: String, kind: AttachmentKind) throws -> AVPlayer {
    try factory.create(attachmentId, kind: kind)
  }

  /// Only the factory's players come through here: one the registry does not hold was released
  /// already, and is left alone.
  public func closePlayer(_ player: AVPlayer) {
    players.release(player)
  }
}
