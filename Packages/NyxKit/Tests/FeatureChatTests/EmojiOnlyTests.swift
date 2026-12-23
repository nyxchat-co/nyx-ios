import CryptoKit
import Foundation
import Testing

@testable import FeatureChat

/// `EmojiOnly`, over the vectors shared with nyx-android.
///
/// PROVENANCE: `Resources/emoji_only_vectors.json` is a byte copy of nyx-android
/// `app/src/test/resources/emoji_only_vectors.json` at commit
/// the nyx-android `feat/jumbomoji` branch,
/// sha256 55d288aa924cf34053d69b42fb7ee26122aff5e287148df50fb0f9e223481010.
struct EmojiOnlyTests {
  struct Vector: Decodable, Sendable {
    let name: String
    let text: String
    let count: Int
  }

  static let data: Data = {
    let url = Bundle.module.url(forResource: "emoji_only_vectors", withExtension: "json")!
    return try! Data(contentsOf: url)
  }()

  static let vectors: [Vector] = {
    struct File: Decodable { let vectors: [Vector] }
    return try! JSONDecoder().decode(File.self, from: data).vectors
  }()

  @Test func fixtureBytesArePinned() {
    let sha = SHA256.hash(data: Self.data).map { String(format: "%02x", $0) }.joined()

    #expect(sha == "55d288aa924cf34053d69b42fb7ee26122aff5e287148df50fb0f9e223481010")
  }

  @Test("the shared vectors", arguments: vectors)
  func sharedVectors(_ vector: Vector) {
    #expect(EmojiOnly.count(vector.text) == vector.count, "\(vector.name)")
  }
}
