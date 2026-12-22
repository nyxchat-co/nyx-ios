import Testing

@testable import NyxAttachments

/// `BlobTransport`, `BlobTarget` and `UploadSession`: the wire names, a target's string forms,
/// which name no URL, handle or token, and the `upload_url` column's encoding, which nyx-android's
/// `ItemUploaderTest` covers through the uploader.
struct BlobTargetTests {
  static let handle = "Zq3k_9LmNoPqRsTuVwXy12"
  static let token = "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo"

  @Test("reads a transport from its exact wire name only")
  func wireNames() {
    #expect(BlobTransport.allCases.map(\.wire) == ["relay"])
    #expect(BlobTransport.fromWire("relay") == .relay)
    for name in ["gcs", "GCS", "Relay", "s3", "", " relay", nil] as [String?] {
      #expect(BlobTransport.fromWire(name) == nil, "\(name ?? "nil")")
    }
  }

  @Test("names a target's transport and nothing of where it points")
  func targetStrings() {
    let targets: [BlobTarget] = [.relay(handle: Self.handle, token: Self.token)]
    #expect(targets.map(\.transport) == [.relay])
    #expect(targets.map(\.description) == ["BlobTarget.Relay"])
    for target in targets {
      var dumped = ""
      dump(target, to: &dumped)
      for text in [String(reflecting: target), dumped] {
        for secret in [Self.handle, Self.token] {
          #expect(!text.contains(secret), "\(secret) in \(text)")
        }
      }
    }
  }

  @Test("keeps an upload's target in its column and reads it back")
  func roundTrip() {
    #expect(
      UploadSession.encode(.relay(handle: Self.handle, token: Self.token))
        == "relay \(Self.handle) \(Self.token)")
    guard
      case .relay(let handle, let token) = UploadSession.decode(
        "relay \(Self.handle) \(Self.token)")
    else {
      Issue.record("expected a relay target")
      return
    }
    #expect(handle == Self.handle)
    #expect(token == Self.token)
  }

  @Test("reads nothing from a column this build cannot read")
  func unreadable() {
    for stored in [
      nil, "", "gcs ", "gcs", "gcs https://storage.googleapis.com/u?id=A", "relay \(Self.handle)",
      "relay \(Self.handle) \(Self.token) extra", "relay  \(Self.token)", "relay \(Self.handle) ",
      "s3 \(Self.handle)",
    ] as [String?] {
      #expect(UploadSession.decode(stored) == nil, "\(stored ?? "nil")")
    }
  }
}
