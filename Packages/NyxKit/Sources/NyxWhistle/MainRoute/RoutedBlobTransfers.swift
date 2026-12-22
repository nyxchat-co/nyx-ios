import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxNetwork
import NyxOnion
import NyxTor

/// The bytes of the main account's blobs (`docs/protocols/attachments.md`, "Mediator control frames
/// and transport"): over the clearnet relay through `BlobHttpClient` while the route is the
/// clearnet, and through Tor to the mediator's onion relay (`TorBlobTransfers`, the isolation key
/// of `MainOnionRoute.keyBlob`) while "Use Tor for all chats" is on. The route is read at each
/// call, so a transfer that was running when the person changed it sends its next range on the new
/// one, and the clearnet client, which carries the `ClearnetGate`, sends nothing once the route is
/// Tor.
///
/// The grants are not here: they stay on the main socket (`BlobControl`), and the socket changes
/// route with the bytes. A grant is good on the relay of the route that issued it and answers `401`
/// on the other, which the transfer layer reads as a grant to ask for again, so an item whose route
/// changed under it is granted anew rather than failed.
///
/// Onion transfers take two places like a whistle account's, and run in the foreground only, as
/// every main transfer does on iOS.
public final class RoutedBlobTransfers: BlobUploads, BlobDownloads, Sendable {
  private let route: MediatorRouteStore
  private let clearnet: any BlobUploads & BlobDownloads
  private let onion: any BlobUploads & BlobDownloads

  public convenience init(
    route: MediatorRouteStore, clearnet: BlobHttpClient, onionRoute: MainOnionRoute,
    onionHosts: OnionHosts, foreground: @escaping @Sendable () -> Bool
  ) {
    let hostIndex = OnionHostIndex()
    self.init(
      route: route, clearnet: clearnet,
      onion: TorBlobTransfers(
        newSender: { TorBlobSender(session: try await onionRoute.blobSession()) },
        urls: OnionBlobUrls(hosts: onionHosts, hostIndex: hostIndex),
        slots: Places(TorBlobTransfers.places), foreground: foreground, hostIndex: hostIndex,
        isOpen: { true }))
  }

  init(
    route: MediatorRouteStore, clearnet: any BlobUploads & BlobDownloads,
    onion: any BlobUploads & BlobDownloads
  ) {
    self.route = route
    self.clearnet = clearnet
    self.onion = onion
  }

  public func put(
    target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64
  ) async throws -> BlobPutResult {
    let transfers = route.isTor ? onion : clearnet
    return try await transfers.put(
      target: target, ciphertextSize: ciphertextSize, file: file, offset: offset, length: length)
  }

  public func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
    let transfers = route.isTor ? onion : clearnet
    return try await transfers.queryUpload(target: target, ciphertextSize: ciphertextSize)
  }

  public func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64, sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    let transfers = route.isTor ? onion : clearnet
    return try await transfers.get(
      target: target, blobId: blobId, ciphertextSize: ciphertextSize, offset: offset, sink: sink)
  }
}
