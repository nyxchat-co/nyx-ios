import Testing

@testable import NyxDesignSystem

/// The table of Android's `AvatarGradientTest`: a linked device must show the same gradient for
/// the same seed. The values come from a reference JavaScript implementation of the same steps.
struct AvatarGradientTests {
  @Test(
    "a seed gives the same hash, pair and angle as on every platform",
    arguments: [
      ("chat-1", UInt32(1_847_519_737), 0, 4.038301226369227),
      ("chat-2", 1_797_186_880, 12, 5.579283625332995),
      ("abc", 440_920_331, 8, 3.67793064684433),
      ("Ünï ☃", 94_048_913, 9, 5.265468116596698),
      ("", 2_166_136_261, 9, 2.4932069319513426),
      ("0000", 3_052_262_101, 2, 0.9386737884791811),
      ("did:peer:2.x", 2_567_987_330, 10, 2.5417601617266223),
      ("b0b", 1_770_002_647, 4, 4.168033929344388),
      ("a", 3_826_002_220, 9, 2.289624870147443),
      ("9f1c2e7a-3b5d-4c8e-9a10-5d6e7f8a9b0c", 3_250_327_436, 10, 5.644083339351586),
    ])
  func tableMatchesAndroid(seed: String, hash: UInt32, pair: Int, angle: Double) {
    #expect(AvatarGradient.fnv1a32(Array(seed.utf8)) == hash)
    let gradient = AvatarGradient(seed: seed)
    #expect(gradient.pair == pair)
    #expect(abs(gradient.angle - angle) < 1e-12)
  }

  @Test("the note to self tile is the gradient of the own seed")
  func noteToSelfUsesOwnSeed() {
    #expect(NoteToSelfAvatar.gradient == AvatarGradient(seed: AvatarGradient.ownSeed))
  }
}
