import CryptoKit
import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// The `profile` and `group-info` frames against `profile_frames_fixture.json`, nyx-android's own
/// file: every frame to the verdict its generator gave it, the revision rules, and the frames this
/// side builds read back.
@Suite
struct ProfileFramesFixtureTests {
  /// The sha256 of the fixture, pinned in `PROVENANCE.md` and in nyx-android's own test.
  private static let pinnedSha256 =
    "29471b5431c64d466c28c2d4fef52f648fa67bec737cc5b27603140b5f7a4748"

  private let fixture: JSONObject

  init() throws {
    fixture = try JSONObject(
      parsing: String(decoding: Fixtures.data("profile_frames_fixture.json"), as: UTF8.self))
  }

  private func cases(_ name: String) throws -> [JSONObject] {
    let array = try #require(fixture.optJSONArray(name))
    return try (0..<array.count).map { try #require(array.optJSONObject($0)) }
  }

  @Test("the fixture is the file PROVENANCE.md pins")
  func fixtureIsPinned() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    let row = try #require(
      provenance.split(separator: "\n").first { $0.hasPrefix("| `profile_frames_fixture.json` |") })
    let digest = SHA256.hash(data: try Fixtures.data("profile_frames_fixture.json"))
      .map { String(format: "%02x", $0) }.joined()

    #expect(digest == Self.pinnedSha256)
    #expect(String(try #require(row.split(separator: "`").dropLast().last)) == digest)
  }

  @Test("reads every frame to the verdict the generator gave it")
  func readsEveryFrame() throws {
    for item in try cases("frames") {
      let label = item.optString("name")
      let body = item.opt("body")
      let frame: ProfileFrame? =
        switch item.optString("type") {
        case DIDCommType.profile.rawValue: ProfileCodec.parseProfile(body)
        case DIDCommType.groupInfo.rawValue: ProfileCodec.parseGroupInfo(body)
        default: nil
        }

      if !item.optBoolean("valid") {
        #expect(frame == nil, "\(label)")
        continue
      }
      let expect = try #require(item.optJSONObject("expect"), "\(label)")
      let read = try #require(frame, "\(label)")
      #expect(read.groupId == expect.optNonEmptyString("group_id"), "\(label)")
      let name = expect.optJSONObject("name")
      #expect(read.name?.rev == name?.optLong("rev"), "\(label)")
      #expect(read.name?.value == name?.optString("value"), "\(label)")
      let avatar = expect.optJSONObject("avatar")
      #expect(read.avatar?.rev == avatar?.optLong("rev"), "\(label)")
      let digest = read.avatar?.jpeg.map { Self.sha256Hex($0) }
      #expect(digest == avatar?.opt("sha256")?.stringValue, "\(label)")
    }
  }

  private static func sha256Hex(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  @Test("a register applies only above the stored revision")
  func supersedes() throws {
    for item in try cases("supersedes") {
      #expect(
        ProfileCodec.supersedes(item.optLong("incoming"), item.optLong("stored"))
          == item.optBoolean("applies"), "\(item.optString("name"))")
    }
  }

  @Test("mints the revision of a change the way the generator did")
  func nextRev() throws {
    let limits = try #require(fixture.optJSONObject("limits"))
    #expect(limits.optLong("max_rev") == ProfileCodec.maxRev)
    #expect(limits.optLong("max_avatar_bytes") == Int64(ProfileCodec.maxAvatarBytes))
    #expect(limits.optLong("max_avatar_base64_chars") == Int64(ProfileCodec.maxAvatarBase64Length))
    for item in try cases("next_rev") {
      let expected = item.opt("expect")?.integerValue
      #expect(
        ProfileCodec.nextRev(stored: item.optLong("stored"), nowMs: item.optLong("now_ms"))
          == expected, "\(item.optString("name"))")
    }
  }

  @Test("builds frames that read back to the same name and picture")
  func buildsFrames() throws {
    let name = ProfileName(rev: 7, value: "Ana")
    let avatar = ProfileAvatar(rev: 8, jpeg: [0xFF, 0xD8, 0xFF, 0xE0, 1, 2])

    let profile = try JSONObject(
      parsing: ProfileCodec.profileFrameOf(name, from: "did:from", to: "did:to"))
    let groupInfo = try JSONObject(
      parsing: ProfileCodec.groupInfoFrameOf(
        groupId: "group-1", name, from: "did:from", to: "did:to"))

    #expect(profile.optString("type") == DIDCommType.profile.rawValue)
    #expect(groupInfo.optString("type") == DIDCommType.groupInfo.rawValue)
    #expect(profile.optJSONArray("to")?.optString(0) == "did:to")
    #expect(ProfileCodec.parseProfile(profile.opt("body"))?.name == name)
    let read = ProfileCodec.parseGroupInfo(groupInfo.opt("body"))
    #expect(read?.groupId == "group-1")
    #expect(read?.name == name)

    let withPicture = try JSONObject(
      parsing: ProfileCodec.profileFrameOf(name, avatar: avatar, from: "did:from", to: "did:to"))
    let removal = try JSONObject(
      parsing: ProfileCodec.profileFrameOf(
        avatar: ProfileAvatar(rev: 9, jpeg: nil), from: "did:from", to: "did:to"))
    #expect(ProfileCodec.parseProfile(withPicture.opt("body"))?.avatar == avatar)
    #expect(
      ProfileCodec.parseProfile(removal.opt("body"))?.avatar == ProfileAvatar(rev: 9, jpeg: nil))
    #expect(ProfileCodec.parseProfile(removal.opt("body"))?.name == nil)
  }
}
