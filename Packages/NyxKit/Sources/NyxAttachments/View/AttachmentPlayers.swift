import AVFoundation
import Foundation

/// The players `AttachmentPlayerFactory` built and nothing has released yet
/// (`docs/protocols/attachments.md`, "On the device", the attachments protocol). The app lock
/// pauses and releases every one of them (`releaseAll()`, which `TransferLockCleanup` calls through
/// `AttachmentPlayersCleanup`); a screen done with its player releases it through `release(_:)`,
/// which forgets it. A screen that outlives the lock finds its player already released:
/// `release(_:)` then leaves it alone, so no player is released twice.
///
/// Releasing a player pauses it, takes its item away, so nothing of the item stays in it, and ends
/// what the factory set up with it: its resource loader stops serving bytes, and it no longer
/// follows the audio route. Main actor only, as the players are.
@MainActor
public final class AttachmentPlayers {
  /// A player held, with what releasing it ends.
  private struct Held {
    let player: AVPlayer
    let onRelease: () -> Void
  }

  /// In the order they were built.
  private var players: [Held] = []

  public init() {}

  /// How many players are held.
  var count: Int { players.count }

  /// Holds `player` until it is released, with `onRelease` to run then.
  func register(_ player: AVPlayer, onRelease: @escaping () -> Void = {}) {
    players.append(Held(player: player, onRelease: onRelease))
  }

  /// Releases `player`, which its screen no longer shows, and forgets it; one no longer held was
  /// released already.
  public func release(_ player: AVPlayer) {
    guard let index = players.firstIndex(where: { $0.player === player }) else { return }
    Self.release(players.remove(at: index))
  }

  /// Pauses every player held and keeps it, for a screen that shows another player over its own
  /// (the system player of a video's "Open with"): one audible player at a time.
  public func pauseAll() {
    for entry in players { entry.player.pause() }
  }

  /// The app lock's part: pauses every player held, releases it and forgets it.
  public func releaseAll() {
    let held = players
    players = []
    for entry in held { Self.release(entry) }
  }

  private static func release(_ held: Held) {
    held.player.pause()
    held.player.replaceCurrentItem(with: nil)
    held.onRelease()
  }
}

/// The app lock's part (`TransferLockCleanup`): `releaseAll()`.
extension AttachmentPlayers: AttachmentPlayersCleanup {}
