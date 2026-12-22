import CryptoKit
import Foundation

/// The receiver checks of `docs/protocols/attachments.md`, "Blob format `nyx-blob-1`" for one
/// `nyx-blob-1` object, made as its bytes land, in pieces of any size: a download, and a download
/// resumed by first feeding the verifier what an earlier attempt stored.
///
/// The checks run in the order `BlobCipher.decrypt` runs them, with the same `BlobFormatError`
/// for each:
/// 1. the object is exactly `ct_size` bytes: `update(_:)` refuses the piece that would pass it
///    before it takes a byte of it, and `finish()` refuses an object that ended short;
/// 2. the header fields, then the commitment, as soon as the header has landed;
/// 3. every chunk opens under its index and its expected final flag, as soon as its last byte has
///    landed, which rejects truncation, extension and reordering before the rest arrives;
/// 4. at `finish()`, the SHA-256 of the whole object equals the descriptor's digest;
/// 5. at `finish()`, every padding byte is zero.
///
/// The plaintext of each chunk is checked and zeroed at once; nothing of it leaves. Once a check
/// failed, every later call fails too. Not safe for use from several threads at once.
public final class BlobVerifier {
  private let key: Data
  private let size: Int64
  private let paddedSize: Int64
  private let digest: Data

  /// `ct_size`: the exact length of the object.
  public let ciphertextSize: Int64

  /// How many bytes of the object were taken.
  public private(set) var received: Int64 = 0

  private let chunkCount: Int
  private var objectDigest = SHA256()

  private var header = [UInt8](repeating: 0, count: NyxBlob.headerSize)
  private var headerFilled = 0
  private var keys: BlobKeys?

  /// The chunk being filled: its index, and how many of its sealed bytes have landed.
  private var sealed = [UInt8](repeating: 0, count: NyxBlob.ciphertextChunkSize)
  private var chunkIndex = 0
  private var chunkFilled = 0

  private var contentLeft: Int64
  private var paddingIsZero = true
  private var failure: BlobFormatError?

  /// A verifier for the descriptor's `key`, `size`, `paddedSize` and `digest`.
  ///
  /// - Throws: `BlobFormatError` with `invalidParameters` for values the format cannot hold.
  public init(key: Data, size: Int64, paddedSize: Int64, digest: Data) throws {
    try BlobCipher.checkParameters(key: key, size: size, paddedSize: paddedSize)
    guard digest.count == NyxBlob.digestSize else { throw BlobFormatError(.invalidParameters) }
    self.key = key
    self.size = size
    self.paddedSize = paddedSize
    self.digest = digest
    ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: paddedSize)
    chunkCount = try NyxBlob.chunkCount(paddedSize: paddedSize)
    contentLeft = size
  }

  /// Takes `bytes`, the next bytes of the object.
  ///
  /// - Throws: `BlobFormatError` when the bytes would pass `ct_size` (none of them is taken then),
  ///   or the header or a chunk they complete fails its check.
  public func update(_ bytes: some ContiguousBytes) throws {
    if let failure { throw failure }
    try bytes.withUnsafeBytes { try update(buffer: $0) }
  }

  /// The checks that can only be made once the whole object has landed.
  ///
  /// - Throws: `BlobFormatError` when the object ended short, its digest differs, or a padding
  ///   byte is not zero.
  public func finish() throws {
    if let failure { throw failure }
    if received < ciphertextSize { try fail(BlobFormatError(.truncated)) }
    // A digest can be taken once: the hash starts over, as Android's `MessageDigest.digest()` does
    let computed = Data(objectDigest.finalize())
    objectDigest = SHA256()
    if !constantTimeEquals(computed, digest) { try fail(BlobFormatError(.digestMismatch)) }
    if !paddingIsZero { try fail(BlobFormatError(.nonZeroPadding)) }
  }

  private func update(buffer bytes: UnsafeRawBufferPointer) throws {
    if Int64(bytes.count) > ciphertextSize - received {
      try fail(BlobFormatError(.trailingData))
    }
    do {
      objectDigest.update(bufferPointer: bytes)
      received += Int64(bytes.count)
      var position = 0
      while position < bytes.count {
        let rest = UnsafeRawBufferPointer(rebasing: bytes[position...])
        if let keys {
          position += try takeChunk(rest, keys: keys)
        } else {
          position += try takeHeader(rest)
        }
      }
    } catch let error as BlobFormatError {
      try fail(error)
    }
  }

  private func takeHeader(_ bytes: UnsafeRawBufferPointer) throws -> Int {
    let taken = min(bytes.count, header.count - headerFilled)
    copy(UnsafeRawBufferPointer(rebasing: bytes[..<taken]), into: &header, at: headerFilled)
    headerFilled += taken
    if headerFilled == header.count { keys = try BlobKeys.openHeader(header, key: key) }
    return taken
  }

  private func takeChunk(_ bytes: UnsafeRawBufferPointer, keys: BlobKeys) throws -> Int {
    let chunkSize = NyxBlob.chunkPlaintextSize(paddedSize: paddedSize, index: chunkIndex)
    let sealedSize = chunkSize + NyxBlob.tagSize
    let taken = min(bytes.count, sealedSize - chunkFilled)
    copy(UnsafeRawBufferPointer(rebasing: bytes[..<taken]), into: &sealed, at: chunkFilled)
    chunkFilled += taken
    if chunkFilled == sealedSize {
      let index = chunkIndex
      var plaintext = try sealed.withUnsafeBytes { buffer in
        try keys.open(
          index: index,
          isFinal: index == chunkCount - 1,
          header: header,
          sealed: UnsafeRawBufferPointer(rebasing: buffer[..<sealedSize])
        )
      }
      let contentInChunk = Int(min(contentLeft, Int64(chunkSize)))
      paddingIsZero =
        paddingIsZero
        && plaintext.withUnsafeBytes {
          isAllZero(UnsafeRawBufferPointer(rebasing: $0[contentInChunk..<chunkSize]))
        }
      contentLeft -= Int64(contentInChunk)
      plaintext.wipe()
      chunkIndex += 1
      chunkFilled = 0
    }
    return taken
  }

  private func copy(_ bytes: UnsafeRawBufferPointer, into buffer: inout [UInt8], at offset: Int) {
    buffer.withUnsafeMutableBytes { destination in
      UnsafeMutableRawBufferPointer(rebasing: destination[offset..<offset + bytes.count])
        .copyMemory(from: bytes)
    }
  }

  private func fail(_ error: BlobFormatError) throws -> Never {
    failure = error
    throw error
  }
}

extension BlobVerifier: CustomStringConvertible, CustomReflectable {
  public var description: String {
    "BlobVerifier(received=\(received), ciphertextSize=\(ciphertextSize))"
  }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: ["received": received, "ciphertextSize": ciphertextSize],
      displayStyle: .class
    )
  }
}
