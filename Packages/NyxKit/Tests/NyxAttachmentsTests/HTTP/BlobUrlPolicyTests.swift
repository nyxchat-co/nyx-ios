import Foundation
import NyxProtocol
import Testing

@testable import NyxAttachments

/// `BlobUrlPolicy`: the only URLs the app follows for a blob (`docs/protocols/attachments.md`,
/// "Mediator control frames and transport"). A relay grant names a handle, which is resolved
/// against the pinned mediator origin; nothing else is followed, the `gcs` transport and its Google
/// origin being gone. The port of nyx-android's `BlobUrlPolicyTest` as it stands after nyx-android
/// 81e0209, then the app's own origin config.
struct BlobUrlPolicyTests {
  static let mediator = "https://mediator.nyxchat.co"
  static let handle = "Zq3k_9LmNoPqRsTuVwXy12"

  let policy = BlobUrlPolicy(mediatorOrigin: mediator)

  private static func url(_ text: String) throws -> URL {
    try #require(URL(string: text))
  }

  // MARK: - relay

  @Test("should read the handle of a relay grant only from the exact relay path")
  func relayHandles() {
    let handle = Self.handle
    #expect(BlobUrlPolicy.relayHandleOf("/blob/v1/\(handle)") == handle)
    let urls = [
      "https://evil.example/blob/v1/\(handle)",
      "\(Self.mediator)/blob/v1/\(handle)",
      "//evil.example/blob/v1/\(handle)",
      "/blob/v1/\(handle)/",
      "/blob/v1/\(handle)?x=1",
      "/blob/v1/\(handle)#x",
      "/blob/v1/\(handle)A",
      "/blob/v1/\(handle.dropFirst())",
      "/blob/v1/\(handle.dropLast())+",
      "/blob/v1/\(handle.dropLast())=",
      "/blob/v2/\(handle)",
      "blob/v1/\(handle)",
      " /blob/v1/\(handle)",
      "/blob/v1/\(handle)\n",
    ]
    for url in urls {
      #expect(BlobUrlPolicy.relayHandleOf(url) == nil, "\(url)")
    }
  }

  @Test("should build the relay URL on the pinned mediator origin from a checked handle")
  func relayUrl() {
    #expect(
      policy.relayUrl(Self.handle)?.absoluteString == "\(Self.mediator)/blob/v1/\(Self.handle)")
    let handles = [
      "", "short", Self.handle.replacingOccurrences(of: "_", with: "/"), "..%2F..%2Forgs%2Fevil_x",
      "Zq3k_9LmNoPqRsTuVwXy1\u{0000}",
    ]
    for handle in handles {
      #expect(policy.relayUrl(handle) == nil, "\(handle)")
    }
  }

  @Test("should give no relay URL without an HTTPS mediator origin")
  func noRelayWithoutHttps() {
    #expect(BlobUrlPolicy(mediatorOrigin: nil).relayUrl(Self.handle) == nil)
    #expect(
      BlobUrlPolicy(mediatorOrigin: "http://10.0.2.2:8080").relayUrl(Self.handle) == nil)
  }

  // MARK: - The allowlist

  @Test("should allow requests to the mediator origin only, by scheme, host and port")
  func allowlist() throws {
    #expect(policy.isAllowedOrigin(try Self.url("\(Self.mediator)/blob/v1/\(Self.handle)")))

    let urls = [
      "https://storage.googleapis.com/upload/storage/v1/b/nyx-blobs/o?upload_id=A",
      "https://evil.example/x",
      "https://www.googleapis.com/x",
      "http://mediator.nyxchat.co/blob/v1/\(Self.handle)",
      "https://mediator.nyxchat.co:444/blob/v1/\(Self.handle)",
      "https://other.nyxchat.co/blob/v1/\(Self.handle)",
    ]
    for url in urls {
      #expect(!policy.isAllowedOrigin(try Self.url(url)), "\(url)")
    }
    #expect(!BlobUrlPolicy(mediatorOrigin: nil).isAllowedOrigin(try Self.url("\(Self.mediator)/x")))
  }

  @Test("the app's policy takes the mediator origin of its config, or no relay without one")
  func originConfig() throws {
    let app = BlobUrlPolicy(originConfig: MediatorOriginConfig(origin: Self.mediator))
    #expect(app.relayUrl(Self.handle)?.absoluteString == "\(Self.mediator)/blob/v1/\(Self.handle)")
    #expect(
      !app.isAllowedOrigin(
        try Self.url("https://storage.googleapis.com/upload/storage/v1/b/nyx-blobs/o")))
    #expect(
      BlobUrlPolicy(originConfig: MediatorOriginConfig(origin: nil)).relayUrl(Self.handle) == nil)
  }
}
