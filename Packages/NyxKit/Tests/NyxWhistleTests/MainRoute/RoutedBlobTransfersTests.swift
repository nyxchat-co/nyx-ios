import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxFoundation
import NyxNetwork
import NyxTestSupport
import Testing
import os

@testable import NyxWhistle

/// `RoutedBlobTransfers`: nyx-android's `RoutedBlobTransfersTest`. Each call goes to the transfers
/// of the route it finds, so a route that changed between two calls of one item moves the rest.
@Suite(.timeLimit(.minutes(1)))
struct RoutedBlobTransfersTests {
  private final class Lane: BlobUploads, BlobDownloads {
    private let calls = OSAllocatedUnfairLock(initialState: [String]())
    var recorded: [String] { calls.withLock { $0 } }

    func put(target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64)
      async throws -> BlobPutResult
    {
      calls.withLock { $0.append("put") }
      return .complete
    }

    func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
      calls.withLock { $0.append("query") }
      return .complete
    }

    func get(
      target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64,
      sink: any BlobByteSink
    ) async throws -> BlobGetResult {
      calls.withLock { $0.append("get") }
      return .received(bytes: 0)
    }
  }

  private let target = BlobTarget.relay(handle: "Zq3k_9LmNoPqRsTuVwXy12", token: "t")

  private func run(_ transfers: RoutedBlobTransfers) async throws {
    let file = URL(fileURLWithPath: "/nonexistent")
    _ = try await transfers.queryUpload(target: target, ciphertextSize: 1)
    _ = try await transfers.put(
      target: target, ciphertextSize: 1, file: file, offset: 0, length: 1)
    _ = try await transfers.get(
      target: target, blobId: "b", ciphertextSize: 1, offset: 0, sink: DiscardingSink())
  }

  @Test("every call goes to the lane of the route read at that call")
  func followsTheRoute() async throws {
    let route = MediatorRouteStore.chosen(preferences: FlakyAutoDownloadPreferences())
    let clearnet = Lane()
    let onion = Lane()
    let transfers = RoutedBlobTransfers(route: route, clearnet: clearnet, onion: onion)

    try await run(transfers)
    route.setLevel(.tor)
    try await run(transfers)
    route.setLevel(.standard)
    _ = try await transfers.queryUpload(target: target, ciphertextSize: 1)

    #expect(clearnet.recorded == ["query", "put", "get", "query"])
    #expect(onion.recorded == ["query", "put", "get"])
  }
}
