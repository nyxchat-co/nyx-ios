import CryptoKit
import Foundation
import Testing

@testable import FeatureChat

/// `EmojiOnly`, over the vectors shared with nyx-android.
///
/// PROVENANCE: `Resources/emoji_only_vectors.json` is a byte copy of nyx-android
/// `app/src/test/resources/emoji_only_vectors.json` at commit
/// 04ea11df (branch `feat/big-emoji`),
/// sha256 e5251bec0745376f99ab131b2f7b63ef228e11b017f0b78d92cc5d669ff3b0c4.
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

    #expect(sha == "e5251bec0745376f99ab131b2f7b63ef228e11b017f0b78d92cc5d669ff3b0c4")
  }

  @Test("the shared vectors", arguments: vectors)
  func sharedVectors(_ vector: Vector) {
    #expect(EmojiOnly.count(vector.text) == vector.count, "\(vector.name)")
  }
}
