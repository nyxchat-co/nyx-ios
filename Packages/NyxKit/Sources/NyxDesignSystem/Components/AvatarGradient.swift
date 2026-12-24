import NyxDomain
import SwiftUI

/// Which gradient of the palette an avatar without a picture takes, and at what angle, from a seed
/// alone. The seed is the id of the chat or of the group, which only this phone and its linked
/// devices hold; it is never drawn, sent or logged. Android, desktop and iOS compute the same pair
/// and angle from the same seed (`AvatarGradient.kt`), so a linked device shows the same tile.
public struct AvatarGradient: Hashable, Sendable {
  /// The seed of our own avatar: the id of the note to self that every linked device names the
  /// note by (Android's `Conversation.NOTE_TO_SELF_SYNC_ID`), since each device's own note row has
  /// an id of its own.
  public static let ownSeed = Conversation.noteToSelfSyncId

  /// How many gradients the palette holds.
  static let pairs = 16
  /// How far past the tile's own diagonal the gradient runs, as a share of it.
  private static let reach = 1.2
  private static let baseAngles: [Double] = [0.25, 0.75, 1.25, 1.75]

  /// The index of the gradient in the palette, 0 up to `pairs`.
  let pair: Int
  /// The direction of the gradient, in radians.
  let angle: Double

  public init(seed: String) {
    var next = Self.random(seed: Self.fnv1a32(Array(seed.utf8)))
    pair = Int(next() * Double(Self.pairs))
    let quarter = Int(next() * Double(Self.baseAngles.count))
    angle = Self.baseAngles[quarter] * Double.pi + (next() - 0.5) * 0.5
  }

  /// The gradient over the tile, from the pair's first colour to its second, in `palette`.
  func fill(in palette: NyxPalette) -> LinearGradient {
    let x = cos(angle) / 2 * Self.reach
    let y = sin(angle) / 2 * Self.reach
    return LinearGradient(
      colors: [palette.avatarPalette[2 * pair].color, palette.avatarPalette[2 * pair + 1].color],
      startPoint: UnitPoint(x: 0.5 - x, y: 0.5 - y),
      endPoint: UnitPoint(x: 0.5 + x, y: 0.5 + y))
  }

  /// FNV-1a over the bytes, 32 bits: the same on every platform, unlike `Hasher`.
  static func fnv1a32(_ bytes: [UInt8]) -> UInt32 {
    bytes.reduce(0x811c_9dc5) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
  }

  /// Mulberry32 from `seed`: each call gives a number in [0, 1).
  private static func random(seed: UInt32) -> () -> Double {
    var a = seed
    return {
      a = a &+ 0x6D2B_79F5
      var t = (a ^ (a >> 15)) &* (1 | a)
      t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
      return Double(t ^ (t >> 14)) / 4_294_967_296.0
    }
  }
}
