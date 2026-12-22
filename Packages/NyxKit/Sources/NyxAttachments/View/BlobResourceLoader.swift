import AVFoundation
import Foundation
import NyxDomain
import os

/// One loading request of the player's asset, as `BlobResourceLoader` serves it:
/// `AVAssetResourceLoadingRequest` outside tests.
protocol ResourceLoadingRequest: AnyObject, Sendable {
  /// The identity AVFoundation's cancel names the request by: the request itself, or the
  /// AVFoundation request it stands for.
  var loadingIdentity: ObjectIdentifier { get }
  /// The URL the asset asks for.
  var url: URL? { get }
  /// Whether the request asks for the content type and length.
  var wantsContentInformation: Bool { get }
  /// The bytes the request asks for: from `offset`, `length` of them or all to the end for nil;
  /// nil when it asks for no bytes.
  var dataRange: (offset: Int64, length: Int64?)? { get }

  func setContentInformation(contentType: String, contentLength: Int64)
  func respond(with data: Data)
  func finishLoading()
  func finishLoading(with error: any Error)
}

extension ResourceLoadingRequest {
  var loadingIdentity: ObjectIdentifier { ObjectIdentifier(self) }
}

/// The resource loader of one item's player (`docs/protocols/attachments.md`, "On the device"):
/// AVFoundation asks it for the bytes of `nyx-attachment:<id>`, and it serves each request from a
/// `BlobDataSource` of its own, decrypted as it reads, in pieces of `responseSize` bytes. The iOS
/// counterpart of Media3's progressive media source over nyx-android's `BlobDataSource.Factory`:
/// every load reads that one item, and a request for any other is refused.
///
/// Nothing is written anywhere: the plaintext goes from the chunk in hand to AVFoundation, and no
/// cache sits between them.
///
/// A request runs in a task of its own. AVFoundation's cancel cancels that task, which ends a read
/// that waits for a download; `invalidate()`, which the player's release calls, cancels every one
/// and refuses those that come after. The source a request opened closes when it ends, whichever
/// way.
final class BlobResourceLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
  /// How many bytes go to AVFoundation in one response.
  static let responseSize = 64 * 1024

  private struct State: Sendable {
    var loads: [ObjectIdentifier: Task<Void, Never>] = [:]
    var isInvalidated = false
  }

  /// The queue AVFoundation calls the delegate on.
  let queue = DispatchQueue(label: "nyx.attachments.blob-resource-loader")

  private let makeSource: @Sendable () -> BlobDataSource
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// A loader whose requests each read a source `makeSource` makes.
  init(makeSource: @escaping @Sendable () -> BlobDataSource) {
    self.makeSource = makeSource
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    serve(AVResourceLoadingRequest(loadingRequest))
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    didCancel loadingRequest: AVAssetResourceLoadingRequest
  ) {
    cancel(ObjectIdentifier(loadingRequest))
  }

  /// Starts serving `request`; false, which tells AVFoundation the resource cannot be loaded, once
  /// the loader is invalidated.
  @discardableResult
  func serve(_ request: any ResourceLoadingRequest) -> Bool {
    let id = request.loadingIdentity
    return state.withLock { state in
      if state.isInvalidated { return false }
      let makeSource = makeSource
      state.loads[id] = Task { [weak self] in
        await Self.load(request, from: makeSource())
        self?.finished(id)
      }
      return true
    }
  }

  /// Cancels the request whose identity is `id`, if it is still served.
  func cancel(_ id: ObjectIdentifier) {
    state.withLock { $0.loads.removeValue(forKey: id) }?.cancel()
  }

  /// Cancels every request still served and refuses those that come after.
  func invalidate() {
    let loads = state.withLock { state in
      state.isInvalidated = true
      defer { state.loads = [:] }
      return Array(state.loads.values)
    }
    for load in loads { load.cancel() }
  }

  /// How many requests are served now.
  var loadCount: Int { state.withLock { $0.loads.count } }

  private func finished(_ id: ObjectIdentifier) {
    state.withLock { _ = $0.loads.removeValue(forKey: id) }
  }

  /// Serves `request` from `source`, and closes `source`.
  private static func load(_ request: any ResourceLoadingRequest, from source: BlobDataSource)
    async
  {
    defer { source.close() }
    do {
      let range = request.dataRange
      guard let url = request.url else { throw BlobDataSourceError(AttachmentViewError(.missing)) }
      _ = try await source.open(
        BlobDataSpec(
          url: url, position: range?.offset ?? 0, length: range == nil ? 0 : range?.length))
      if request.wantsContentInformation {
        request.setContentInformation(
          contentType: source.kind == .voice ? AVFileType.m4a.rawValue : AVFileType.mp4.rawValue,
          contentLength: source.size)
      }
      if range != nil {
        while let bytes = try await source.read(responseSize) {
          try Task.checkCancellation()
          request.respond(with: bytes)
        }
      }
      try Task.checkCancellation()
      request.finishLoading()
    } catch is CancellationError {
      // Cancelled by AVFoundation or by the release: nothing more is owed to the request
    } catch {
      request.finishLoading(with: nsError(error))
    }
  }

  /// `error` as AVFoundation takes it: an `NSURLErrorDomain` error with its code and nothing else,
  /// so no id or path reaches the player's error.
  static func nsError(_ error: any Error) -> NSError {
    let code: Int
    switch (error as? BlobDataSourceError)?.code {
    case .fileNotFound: code = NSURLErrorFileDoesNotExist
    case .readPositionOutOfRange: code = NSURLErrorDataLengthExceedsMaximum
    case .unspecified, nil: code = NSURLErrorUnknown
    }
    return NSError(domain: NSURLErrorDomain, code: code)
  }
}

/// An `AVAssetResourceLoadingRequest` as `BlobResourceLoader` serves it, answered by the one task
/// that serves it.
final class AVResourceLoadingRequest: ResourceLoadingRequest {
  let request: AVAssetResourceLoadingRequest

  init(_ request: AVAssetResourceLoadingRequest) {
    self.request = request
  }

  var loadingIdentity: ObjectIdentifier { ObjectIdentifier(request) }

  var url: URL? { request.request.url }

  var wantsContentInformation: Bool { request.contentInformationRequest != nil }

  var dataRange: (offset: Int64, length: Int64?)? {
    guard let data = request.dataRequest else { return nil }
    return (
      data.requestedOffset,
      data.requestsAllDataToEndOfResource ? nil : Int64(data.requestedLength)
    )
  }

  func setContentInformation(contentType: String, contentLength: Int64) {
    guard let information = request.contentInformationRequest else { return }
    information.contentType = contentType
    information.contentLength = contentLength
    information.isByteRangeAccessSupported = true
  }

  func respond(with data: Data) {
    request.dataRequest?.respond(with: data)
  }

  func finishLoading() {
    request.finishLoading()
  }

  func finishLoading(with error: any Error) {
    request.finishLoading(with: error)
  }
}
