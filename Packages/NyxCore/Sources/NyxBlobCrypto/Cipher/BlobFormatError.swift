/// An object that is not a valid `nyx-blob-1` object for the descriptor it arrived under
/// (`docs/protocols/attachments.md`, "Blob format `nyx-blob-1`"). The item becomes `CORRUPT` and
/// its file is deleted. The port of nyx-android's `BlobFormatException`.
///
/// `reason` names the check that failed, with the stable `Reason.code` the shared vectors use
/// (`blob_fixture.json`, `errors`). The description carries the code only, and the chunk for
/// `chunkAuthentication`: nothing from the object, the key or the descriptor.
public struct BlobFormatError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The checks of the attachments protocol, in the order a reader applies them.
  public enum Reason: String, CaseIterable, Sendable {
    /// Descriptor values the format cannot hold: `size > padded_size`, `padded_size` above
    /// 100 MiB, or a key or digest that is not 32 bytes. Checked before any byte is read.
    case invalidParameters = "invalid_parameters"

    /// Step 1: the object is shorter than `ct_size`.
    case truncated = "truncated"

    /// Step 1: the object is longer than `ct_size`.
    case trailingData = "trailing_data"

    /// Step 2: bytes 0–3 are not `NYXB`.
    case badMagic = "bad_magic"

    /// Step 2: byte 4 is not `0x01`.
    case unsupportedVersion = "unsupported_version"

    /// Step 2: byte 5 is not `0x10`.
    case unsupportedChunkSize = "unsupported_chunk_size"

    /// Step 2: bytes 6–7 are not zero.
    case reservedNotZero = "reserved_not_zero"

    /// Step 2: the commitment recomputed from the key and the header salt differs.
    case commitmentMismatch = "commitment_mismatch"

    /// Step 3: a chunk does not open under its index and its expected final flag. This is what a
    /// flipped bit, a reordered or duplicated chunk, and a misplaced final flag look like.
    case chunkAuthentication = "chunk_authentication"

    /// Step 4: the SHA-256 of the whole object differs from the descriptor's digest.
    case digestMismatch = "digest_mismatch"

    /// Step 5: a byte between `size` and `padded_size` is not zero.
    case nonZeroPadding = "non_zero_padding"

    /// The code the shared vectors name this check by.
    public var code: String { rawValue }
  }

  public let reason: Reason

  /// The chunk that failed, for `Reason.chunkAuthentication`.
  public let chunkIndex: Int?

  public init(_ reason: Reason, chunkIndex: Int? = nil) {
    self.reason = reason
    self.chunkIndex = chunkIndex
  }

  public var description: String {
    guard let chunkIndex else { return reason.code }
    return "\(reason.code) at chunk \(chunkIndex)"
  }
}

/// The content handed to the encryptor was shorter or longer than the size it was declared as.
/// The size is part of the descriptor, so the object written so far is unusable.
public struct ContentSizeMismatchError: Error, Equatable, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "Content length differs from the declared size" }
}

/// A value outside what a `nyx-blob-1` operation takes, which is a bug of the caller, not a fault
/// of an object: nyx-android's `IllegalArgumentException` from a `require`, and
/// `IndexOutOfBoundsException` from `BlobChunkReader.readChunk`. Descriptor values that arrive
/// with an object are `BlobFormatError.Reason.invalidParameters` instead.
public enum BlobArgumentError: Error, Equatable, Sendable, CustomStringConvertible {
  /// A key `K` that is not 32 bytes, handed to the encryptor.
  case keySize
  /// A header salt that is not 32 bytes.
  case saltSize
  /// Sizes outside `0 ≤ size ≤ paddedSize ≤ 104 857 600`, handed to the encryptor.
  case sizes
  /// A padded size outside `0...104 857 600`.
  case paddedSize
  /// A chunk index that is negative or past the object's last chunk.
  case chunkIndex
  /// A plaintext offset outside the content.
  case offset
  /// A negative length, handed to `BlobBuckets`.
  case length
  /// An HKDF output length outside `1...8 160`.
  case outputLength

  public var description: String {
    switch self {
    case .keySize: "Key is not \(NyxBlob.keySize) bytes"
    case .saltSize: "Salt is not \(NyxBlob.saltSize) bytes"
    case .sizes: "Sizes are outside 0 <= size <= paddedSize <= \(NyxBlob.maxPaddedSize)"
    case .paddedSize: "Padded size is outside 0...\(NyxBlob.maxPaddedSize)"
    case .chunkIndex: "Chunk index is outside the object"
    case .offset: "Offset is outside the content"
    case .length: "Length is negative"
    case .outputLength: "HKDF-SHA256 produces 1 to \(Hkdf.maxLength) bytes"
    }
  }
}

/// A positional read of a stored object asked for bytes past what it holds (yet): nyx-android's
/// `EOFException` from `BlobRandomAccess`. A file still being downloaded throws it for the chunks
/// that have not landed.
public struct BlobEndOfDataError: Error, Equatable, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "Range is beyond the object" }
}
