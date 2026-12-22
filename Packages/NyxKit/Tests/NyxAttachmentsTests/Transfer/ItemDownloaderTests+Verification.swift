import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The tests of `ItemDownloaderTests` on verification; what is never asked for; refusals.
extension ItemDownloaderTests {
  // MARK: - Verification

  @Test("should make a truncated object CORRUPT and delete its file")
  func truncatedIsCorrupt() async throws {
    // Given - the host's whole answer ends 100 bytes short
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(Array(sealed.bytes[0..<(sealed.bytes.count - 100)]))

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an object the host says is shorter than its ct_size CORRUPT")
  func rangeNotSatisfiableIsCorrupt() async throws {
    // Given - a resume past the object's real end
    try await downloading()
    try write(Array(sealed.bytes[0..<10]), to: partFile())
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.fail(.status(code: 416, retryAfterSeconds: nil))

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an extended object CORRUPT the moment it passes ct_size")
  func extendedIsCorrupt() async throws {
    // Given
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serveBytes(sealed.bytes + [UInt8](repeating: 0, count: 16))

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an object the client cut off as too long CORRUPT")
  func tooLargeIsCorrupt() async throws {
    // Given - over-length by its Content-Length, refused before a byte was read
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.fail(.tooLarge)

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an object with reordered chunks CORRUPT before its last chunk lands")
  func reorderedIsCorrupt() async throws {
    // Given - chunks 0 and 1 swapped
    try await downloading()
    let first = Int(try NyxBlob.chunkOffset(0))
    let second = Int(try NyxBlob.chunkOffset(1))
    let chunk = NyxBlob.ciphertextChunkSize
    var reordered = sealed.bytes
    reordered.replaceSubrange(
      first..<(first + chunk), with: sealed.bytes[second..<(second + chunk)])
    reordered.replaceSubrange(
      second..<(second + chunk), with: sealed.bytes[first..<(first + chunk)])
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serveBytes(reordered)

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an object with a flipped header byte CORRUPT")
  func flippedHeaderIsCorrupt() async throws {
    // Given
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    var flipped = sealed.bytes
    flipped[50] ^= 1
    downloads.serveBytes(flipped)

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an object whose digest is not the descriptor's CORRUPT")
  func wrongDigestIsCorrupt() async throws {
    // Given
    try await downloading(
      testReceivedItem(
        Self.itemID, Self.messageID, .downloading, sealed, localFile: Self.localFile,
        digest: Data(repeating: 1, count: 32)))
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make an object with non-zero padding CORRUPT")
  func nonZeroPaddingIsCorrupt() async throws {
    // Given - the descriptor claims 100 bytes fewer than the content sealed, so they read as
    // padding
    try await downloading(
      testReceivedItem(
        Self.itemID, Self.messageID, .downloading, sealed, localFile: Self.localFile,
        size: sealed.size - 100))
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When / Then
    try await expectCorrupt(try await download())
  }

  @Test("should make a stored part that fails verification CORRUPT without asking for a grant")
  func tamperedPartIsCorrupt() async throws {
    // Given - what an earlier attempt stored was tampered with on disk
    try await downloading()
    var tampered = Array(sealed.bytes[0..<100])
    tampered[0] = 0
    try write(tampered, to: partFile())

    // When / Then
    try await expectCorrupt(try await download())
    #expect(grants.downloadRequests.isEmpty)
  }

  func expectCorrupt(_ outcome: DownloadOutcome) async throws {
    #expect(outcome == .settled(.corrupt))
    #expect(try await stored().transferState == TransferState.corrupt.rawValue)
    expectNoFiles()
  }

  // MARK: - What is never asked for

  @Test("should reuse a verified copy of the same blob this device holds, with no grant")
  func reusesAHeldCopy() async throws {
    // Given - the same object, AVAILABLE under another message
    try await db.messages.insertMessage(testReceivedMessage("earlier"))
    try await db.attachments.insertAttachments([
      testReceivedItem("held", "earlier", .available, sealed, localFile: "held.nyxb")
    ])
    try write(sealed.bytes, to: finalFile("held.nyxb"))
    try await downloading()

    // When
    let outcome = try await download()

    // Then - a copy of its own, so deleting either message leaves the other's file
    #expect(outcome == .settled(.available))
    #expect(grants.downloadRequests.isEmpty)
    #expect(try bytes(of: finalFile()) == sealed.bytes)
    #expect(exists(finalFile("held.nyxb")))
  }

  @Test("should make an item CORRUPT when the copy it would reuse fails under its own descriptor")
  func heldCopyFailsUnderOwnDescriptor() async throws {
    // Given - the same blob id held, but this descriptor names another key
    try await db.messages.insertMessage(testReceivedMessage("earlier"))
    try await db.attachments.insertAttachments([
      testReceivedItem("held", "earlier", .available, sealed, localFile: "held.nyxb")
    ])
    try write(sealed.bytes, to: finalFile("held.nyxb"))
    try await downloading(
      testReceivedItem(
        Self.itemID, Self.messageID, .downloading, sealed, localFile: Self.localFile,
        key: Data(repeating: 3, count: 32)))

    // When / Then
    try await expectCorrupt(try await download())
    #expect(grants.downloadRequests.isEmpty)
    #expect(exists(finalFile("held.nyxb")), "the held copy stays")
  }

  @Test(
    "should give an item the state of a blob this device found EXPIRED, or CORRUPT under the same descriptor, with no grant"
  )
  func passesOnHeldStates() async throws {
    for (index, state) in [TransferState.expired, .corrupt].enumerated() {
      // Given
      let blobId = "AAAAAAAAAAAAAAAAAAAAA" + String(Array("ABC")[index])
      try await db.messages.insertMessage(testReceivedMessage("earlier-\(index)"))
      try await db.attachments.insertAttachments([
        testReceivedItem("held-\(index)", "earlier-\(index)", state, sealed, blobId: blobId)
      ])
      try await downloading(
        testReceivedItem(
          "item-\(index)", Self.messageID, .downloading, sealed, index: index, blobId: blobId,
          localFile: "f\(index).nyxb"))

      // When
      let outcome = try await download("item-\(index)")

      // Then
      #expect(outcome == .settled(state))
      #expect(try await stored("item-\(index)").transferState == state.rawValue)
    }
    #expect(grants.downloadRequests.isEmpty)
  }

  @Test("should pass EXPIRED on by blob id whatever the other descriptor's key")
  func passesExpiredByBlobId() async throws {
    // Given - gone is the mediator's answer for the blob id
    try await db.messages.insertMessage(testReceivedMessage("earlier"))
    try await db.attachments.insertAttachments([
      testReceivedItem("held", "earlier", .expired, sealed, key: Data(repeating: 5, count: 32))
    ])
    try await downloading()

    // When / Then
    #expect(try await download() == .settled(.expired))
    #expect(grants.downloadRequests.isEmpty)
  }

  @Test("should fetch a blob another descriptor found CORRUPT under a key of its own")
  func fetchesPastAHostileCorrupt() async throws {
    // Given - a peer named this blob id with a random key, and that row failed its commitment
    try await db.messages.insertMessage(testReceivedMessage("hostile"))
    try await db.attachments.insertAttachments([
      testReceivedItem("held", "hostile", .corrupt, sealed, key: Data(repeating: 5, count: 32))
    ])
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then - the blob is fine under this item's own key
    #expect(outcome == .settled(.available))
    #expect(grants.downloadRequests.count == 1)
    #expect(try bytes(of: finalFile()) == sealed.bytes)
  }

  @Test("should fetch a blob another descriptor found CORRUPT under another digest or size")
  func fetchesPastAnotherDescriptorsCorrupt() async throws {
    let sealed = sealed
    let held: [(String) -> AttachmentRecord] = [
      { blobId in
        testReceivedItem(
          "held-0", "earlier-0", .corrupt, sealed, blobId: blobId,
          digest: Data(repeating: 1, count: 32))
      },
      { blobId in
        testReceivedItem(
          "held-1", "earlier-1", .corrupt, sealed, blobId: blobId, size: sealed.size - 100)
      },
    ]
    for (index, held) in held.enumerated() {
      // Given - a blob of each case's own
      let blobId = "AAAAAAAAAAAAAAAAAAAAA\(index)"
      try await db.messages.insertMessage(testReceivedMessage("earlier-\(index)"))
      try await db.attachments.insertAttachments([held(blobId)])
      try await downloading(
        testReceivedItem(
          "item-\(index)", Self.messageID, .downloading, sealed, index: index, blobId: blobId,
          localFile: "f\(index).nyxb"))
      grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
      downloads.serve(sealed.bytes)

      // When / Then
      #expect(try await download("item-\(index)") == .settled(.available))
    }
    #expect(grants.downloadRequests.count == 2)
  }

  @Test("should fetch a blob another descriptor of it was REFUSED for")
  func fetchesPastARefused() async throws {
    // Given - REFUSED is the receiver's policy for that descriptor, which fetched nothing
    try await db.messages.insertMessage(testReceivedMessage("earlier"))
    try await db.attachments.insertAttachments([
      testReceivedItem("held", "earlier", .refused, sealed)
    ])
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When / Then
    #expect(try await download() == .settled(.available))
    #expect(grants.downloadRequests.count == 1)
  }

  @Test("should leave a row that is not DOWNLOADING alone")
  func leavesOtherStatesAlone() async throws {
    // Given
    try await downloading(testReceivedItem(Self.itemID, Self.messageID, .remote, sealed))

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .gone)
    #expect(try await stored().transferState == TransferState.remote.rawValue)
    #expect(grants.downloadRequests.isEmpty)
  }

  // MARK: - Refusals

  @Test("should wait for the next connection while blob 1 is missing, whether or not for good")
  func waitsWhileFeatureMissing() async throws {
    for permanent in [false, true] {
      // Given
      if permanent {
        var row = try await stored()
        row.transferState = TransferState.downloading.rawValue
        _ = try await db.attachments.updateAttachment(row)
      } else {
        try await downloading()
      }
      grants.failDownload(.featureMissing(permanent: permanent))

      // When
      let outcome = try await download()

      // Then - still to download; a receiver has no FAILED
      #expect(outcome == .waitForConnection)
      #expect(try await stored().transferState == TransferState.downloading.rawValue)
    }
    #expect(downloads.offsets.isEmpty)
  }

  @Test("should try again later after a transient refusal, after the wait it names")
  func retriesTransientRefusal() async throws {
    // Given
    try await downloading()
    grants.failDownload(.refused(code: .rateLimited, retryAfterSeconds: 30))

    // When / Then
    #expect(try await download() == .retry(afterMs: 30_000))
    #expect(try await stored().transferState == TransferState.downloading.rawValue)
  }

  @Test("should stop and leave the item to a tap after a refusal for good")
  func stopsAfterRefusalForGood() async throws {
    // Given - with an earlier attempt's part, which a later tap resumes from
    try await downloading()
    try write(Array(sealed.bytes[0..<100]), to: partFile())
    grants.failDownload(.refused(code: .rateLimited, retryAfterSeconds: 3_600))

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .stopped)
    #expect(try await stored().transferState == TransferState.remote.rawValue)
    #expect(Self.length(of: partFile()) == 100)
  }

  @Test("should ask for a fresh grant when the host refuses the one it has")
  func freshGrantWhenRefused() async throws {
    // Given - a signed URL past its start window
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.fail(.status(code: 403, retryAfterSeconds: nil))
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .settled(.available))
    #expect(grants.downloadRequests.count == 2)
  }

  @Test("should ask for nothing once the session is not usable")
  func asksNothingWithoutSession() async throws {
    // Given
    try await downloading()
    session.usable = false

    // When
    await #expect(throws: CancellationError.self) { try await self.download() }

    // Then - stopped, with the item kept to resume after the PIN
    #expect(grants.downloadRequests.isEmpty)
    #expect(try await stored().transferState == TransferState.downloading.rawValue)
  }

  @Test("should leave an item whose message was deleted meanwhile as gone")
  func deletedMeanwhileIsGone() async throws {
    // Given - the message goes while the GET runs
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let messages = db.messages
    downloads.onGet {
      if let message = try await messages.getMessageById(Self.messageID) {
        try await messages.deleteMessage(message)
      }
    }
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then - nothing left behind for a row that is gone
    #expect(outcome == .gone)
    #expect(try await db.attachments.getAttachment(Self.itemID) == nil)
    expectNoFiles()
  }
}
