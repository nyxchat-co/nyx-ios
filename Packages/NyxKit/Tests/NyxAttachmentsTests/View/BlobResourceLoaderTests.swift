import AVFoundation
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `BlobResourceLoader` (`docs/protocols/attachments.md`, "On the device") against a stand-in for
/// AVFoundation's loading request: the content type and length, the bytes of the range asked for in
/// pieces of 64 KiB, a failure as an `NSURLErrorDomain` error that names nothing, and a cancel or
/// an invalidation that ends a wait for a download; and AVFoundation's cancel of a real asset's
/// request, which names the request by its own identity. iOS only: Media3 needs no loader between
/// the player and `BlobDataSource`.
@Suite("BlobResourceLoader", .timeLimit(.minutes(1)))
struct BlobResourceLoaderTests {
  private static let item = "item-1"

  /// A loading request as AVFoundation makes it, recording its answers.
  final class FakeRequest: ResourceLoadingRequest {
    private struct State {
      var contentType: String?
      var contentLength: Int64?
      var responses: [Data] = []
      var finished = false
      var error: NSError?
    }

    let url: URL?
    let wantsContentInformation: Bool
    let dataRange: (offset: Int64, length: Int64?)?
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(
      url: URL? = BlobDataSource.uriFor(BlobResourceLoaderTests.item),
      wantsContentInformation: Bool = true, dataRange: (offset: Int64, length: Int64?)? = (0, nil)
    ) {
      self.url = url
      self.wantsContentInformation = wantsContentInformation
      self.dataRange = dataRange
    }

    var contentType: String? { state.withLock { $0.contentType } }
    var contentLength: Int64? { state.withLock { $0.contentLength } }
    var responses: [Data] { state.withLock { $0.responses } }
    var isFinished: Bool { state.withLock { $0.finished } }
    var error: NSError? { state.withLock { $0.error } }
    var isAnswered: Bool { isFinished || error != nil }

    func setContentInformation(contentType: String, contentLength: Int64) {
      state.withLock {
        $0.contentType = contentType
        $0.contentLength = contentLength
      }
    }

    func respond(with data: Data) { state.withLock { $0.responses.append(data) } }

    func finishLoading() { state.withLock { $0.finished = true } }

    func finishLoading(with error: any Error) { state.withLock { $0.error = error as NSError } }
  }

  /// The delegate of a real asset: hands each of AVFoundation's loading requests to `loader`, as
  /// the loader's own delegate method does, and keeps them for the test.
  final class Forwarder: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    let loader: BlobResourceLoader
    private let requests = OSAllocatedUnfairLock<[AVAssetResourceLoadingRequest]>(
      uncheckedState: [])

    init(_ loader: BlobResourceLoader) {
      self.loader = loader
    }

    var received: [AVAssetResourceLoadingRequest] { requests.withLock { $0 } }

    func resourceLoader(
      _ resourceLoader: AVAssetResourceLoader,
      shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
      requests.withLock { $0.append(loadingRequest) }
      return loader.resourceLoader(
        resourceLoader, shouldWaitForLoadingOfRequestedResource: loadingRequest)
    }
  }

  /// How many waits the sources made: each one waits until it is cancelled.
  final class Waits: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var started: Int { count.withLock { $0 } }

    func wait() async throws {
      count.withLock { $0 += 1 }
      try await awaitCancellation()
    }
  }

  private let folder = TemporaryFolder()
  private let fake: FakeViewStore
  private let waits = Waits()

  init() {
    fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
  }

  private func loader() -> BlobResourceLoader {
    let store = fake.store
    let waits = waits
    return BlobResourceLoader {
      BlobDataSource(
        attachmentId: Self.item, store: store, cipher: BlobCipher(), clock: { 0 },
        sleep: { _ in try await waits.wait() })
    }
  }

  @Test("a request gets the content type and length, and its bytes in pieces of 64 KiB")
  func servesWholeItem() async throws {
    let content = mp4Content(200_000)
    try fake.putItem(Self.item, content, kind: .video, mediaType: "video/mp4")
    let request = FakeRequest()
    let loader = loader()

    #expect(loader.serve(request))

    #expect(await waitUntil { request.isAnswered })
    #expect(request.isFinished)
    #expect(request.contentType == AVFileType.mp4.rawValue)
    #expect(request.contentLength == 200_000)
    #expect(request.responses.reduce(Data(), +) == Data(content))
    #expect(request.responses.allSatisfy { $0.count <= BlobResourceLoader.responseSize })
    #expect(await waitUntil { loader.loadCount == 0 })
  }

  @Test("a voice note is typed as M4A audio")
  func voiceType() async throws {
    try fake.putItem(
      Self.item, mp4Content(10_000, brand: "M4A "), kind: .voice, mediaType: "audio/mp4")
    let request = FakeRequest(dataRange: nil)

    loader().serve(request)

    #expect(await waitUntil { request.isAnswered })
    #expect(request.contentType == AVFileType.m4a.rawValue)
    #expect(request.contentLength == 10_000)
    #expect(request.responses.isEmpty)
  }

  @Test("a range serves its bytes only")
  func servesRange() async throws {
    let content = mp4Content(200_000)
    try fake.putItem(Self.item, content, kind: .video, mediaType: "video/mp4")
    let request = FakeRequest(wantsContentInformation: false, dataRange: (100_000, 1_000))

    loader().serve(request)

    #expect(await waitUntil { request.isAnswered })
    #expect(request.isFinished)
    #expect(request.contentType == nil)
    #expect(request.responses.reduce(Data(), +) == Data(content[100_000..<101_000]))
  }

  @Test("a request the source refuses fails with a URL error code and nothing else")
  func refusal() async throws {
    let missing = FakeRequest()
    loader().serve(missing)
    #expect(await waitUntil { missing.isAnswered })

    try fake.putItem(Self.item, jpegContent(10_000), kind: .video, mediaType: "video/mp4")
    let mismatch = FakeRequest()
    loader().serve(mismatch)
    #expect(await waitUntil { mismatch.isAnswered })

    let other = FakeRequest(url: BlobDataSource.uriFor("item-2"))
    loader().serve(other)
    #expect(await waitUntil { other.isAnswered })

    #expect(missing.error == NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist))
    #expect(mismatch.error == NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown))
    #expect(other.error == NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist))
    for request in [missing, mismatch, other] {
      #expect(request.error?.userInfo.isEmpty == true)
      #expect(request.responses.isEmpty)
    }
  }

  @Test("a cancelled request ends its wait for a download and is answered no more")
  func cancel() async throws {
    try fake.putDownloading(Self.item, mp4Content(200_000), landed: Int(try NyxBlob.chunkOffset(1)))
    let request = FakeRequest(dataRange: (2 * Int64(NyxBlob.chunkSize), nil))
    let loader = loader()
    loader.serve(request)
    #expect(await waitUntil { self.waits.started == 1 })

    loader.cancel(ObjectIdentifier(request))

    #expect(await waitUntil { loader.loadCount == 0 })
    #expect(!request.isAnswered)
  }

  @Test("AVFoundation's cancel of one of its own requests ends the load serving it")
  func cancelByAVFoundation() async throws {
    try fake.putDownloading(Self.item, mp4Content(200_000), landed: 0)
    let loader = loader()
    let forwarder = Forwarder(loader)
    let asset = AVURLAsset(url: BlobDataSource.uriFor(Self.item))
    asset.resourceLoader.setDelegate(forwarder, queue: loader.queue)
    defer {
      asset.cancelLoading()
      loader.invalidate()
    }
    let loading = Task { _ = try? await asset.load(.duration) }
    defer { loading.cancel() }
    #expect(await waitUntil { self.waits.started == 1 })
    let request = try #require(forwarder.received.first)
    #expect(loader.loadCount == 1)

    loader.resourceLoader(asset.resourceLoader, didCancel: request)

    #expect(await waitUntil { loader.loadCount == 0 })
  }

  @Test("an invalidated loader cancels what it serves and refuses what comes after")
  func invalidate() async throws {
    try fake.putDownloading(Self.item, mp4Content(200_000), landed: Int(try NyxBlob.chunkOffset(1)))
    let waiting = FakeRequest(dataRange: (2 * Int64(NyxBlob.chunkSize), nil))
    let loader = loader()
    loader.serve(waiting)
    #expect(await waitUntil { self.waits.started == 1 })

    loader.invalidate()

    #expect(loader.loadCount == 0)
    #expect(!loader.serve(FakeRequest()))
    #expect(!waiting.isAnswered)
  }
}
