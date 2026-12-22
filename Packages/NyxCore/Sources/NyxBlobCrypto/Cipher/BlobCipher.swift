import CryptoKit
import Foundation

/// `nyx-blob-1` (`docs/protocols/attachments.md`, "Blob format `nyx-blob-1`"): streaming
/// encryption, streaming verified decryption and random access to single chunks of a stored object.
/// See `NyxBlob` for the layout.
///
/// Everything runs on CryptoKit: `AES.GCM` with an explicit nonce, a 16-byte tag and the header
/// as AAD, `HKDF<SHA256>` and `SHA256`, as `docs/protocols/attachments.md` has it. Each AEAD call
/// covers one 64 KiB chunk and nothing larger, so a stream of any length holds one chunk in memory
/// at a time.
///
/// nyx-android and the organisation gateway implement the same format; all three are held to
/// `blob_fixture.json`.
///
/// Keys, digests and blob contents never reach a log, and no error description carries them.
public struct BlobCipher: Sendable {
  public init() {}

  /// A fresh 32-byte `K` for one blob. A key is never reused for a second blob.
  public func newKey() -> Data {
    Self.randomBytes(NyxBlob.keySize)
  }

  /// Encrypts `content` into `output` as one object and returns what the descriptor needs.
  ///
  /// Exactly `size` bytes are read from `content`, which must then be at its end: the size is
  /// enforced while streaming, because the descriptor states it. `paddedSize` defaults to
  /// the size class of `size` (`BlobBuckets.pad`); organisation images to sources use 2 097 152
  /// instead. The salt is fresh for every call, so even a reused `key` would give a fresh
  /// `K_enc`.
  ///
  /// - Throws: `ContentSizeMismatchError` if `content` holds fewer or more than `size` bytes;
  ///   `output` then holds a partial object, which the caller deletes. `BlobArgumentError` if
  ///   `key` is not 32 bytes or the sizes are outside `0 ≤ size ≤ paddedSize ≤ 104 857 600`.
  ///   Whatever `content` or `output` throws.
  public func encrypt(
    content: some BlobByteSource,
    output: some BlobByteSink,
    key: Data,
    size: Int64,
    paddedSize: Int64? = nil
  ) throws -> EncryptedBlob {
    try encrypt(
      content: content,
      output: output,
      key: key,
      size: size,
      paddedSize: paddedSize ?? BlobBuckets.pad(size),
      salt: Self.randomBytes(NyxBlob.saltSize)
    )
  }

  /// `encrypt(content:output:key:size:paddedSize:)` with a chosen `salt`, for the shared vectors.
  func encrypt(
    content: some BlobByteSource,
    output: some BlobByteSink,
    key: Data,
    size: Int64,
    paddedSize: Int64,
    salt: Data
  ) throws -> EncryptedBlob {
    guard key.count == NyxBlob.keySize else { throw BlobArgumentError.keySize }
    guard salt.count == NyxBlob.saltSize else { throw BlobArgumentError.saltSize }
    guard size >= 0, size <= paddedSize, paddedSize <= NyxBlob.maxPaddedSize else {
      throw BlobArgumentError.sizes
    }

    let keys = try BlobKeys.derive(key: key, salt: salt)
    let header = NyxBlob.header(salt: salt, commitment: keys.commitment)
    var digest = SHA256()
    try header.withUnsafeBytes { try output.write($0) }
    digest.update(data: header)

    let chunks = try NyxBlob.chunkCount(paddedSize: paddedSize)
    var plaintext = [UInt8](repeating: 0, count: NyxBlob.chunkSize)
    defer { plaintext.wipe() }
    var contentLeft = size
    if contentLeft == 0 { try Self.requireEnd(content) }
    for index in 0..<chunks {
      let chunkSize = NyxBlob.chunkPlaintextSize(paddedSize: paddedSize, index: index)
      let contentInChunk = Int(min(contentLeft, Int64(chunkSize)))
      try plaintext.withUnsafeMutableBytes { buffer in
        let contentPart = UnsafeMutableRawBufferPointer(rebasing: buffer[..<contentInChunk])
        guard try Self.readFully(content, into: contentPart) else {
          throw ContentSizeMismatchError()
        }
        // The rest of the chunk is padding: zero bytes.
        UnsafeMutableRawBufferPointer(rebasing: buffer[contentInChunk..<chunkSize])
          .initializeMemory(as: UInt8.self, repeating: 0)
      }
      if contentInChunk > 0 {
        contentLeft -= Int64(contentInChunk)
        if contentLeft == 0 { try Self.requireEnd(content) }
      }

      let sealed = try plaintext.withUnsafeBytes { buffer in
        try keys.seal(
          index: index,
          isFinal: index == chunks - 1,
          header: header,
          plaintext: UnsafeRawBufferPointer(rebasing: buffer[..<chunkSize])
        )
      }
      for part in [sealed.ciphertext, sealed.tag] {
        try part.withUnsafeBytes { try output.write($0) }
        digest.update(data: part)
      }
    }
    return EncryptedBlob(
      size: size,
      paddedSize: paddedSize,
      ciphertextSize: try NyxBlob.ciphertextSize(paddedSize: paddedSize),
      digest: Data(digest.finalize())
    )
  }

  /// Reads the object from `input`, checks it against the descriptor's `key`, `size`,
  /// `paddedSize` and `digest`, and writes its content (the first `size` bytes of the padded
  /// plaintext) to `output`.
  ///
  /// The checks run in the order of the attachments protocol:
  /// 1. the object is exactly `ct_size` bytes; reading stops one byte past it at most;
  /// 2. the header fields, then the commitment;
  /// 3. every chunk opens under its index and its expected final flag;
  /// 4. the SHA-256 of the whole object equals `digest`;
  /// 5. every padding byte is zero.
  ///
  /// Steps 2 and 3 gate what reaches `output`: content is written chunk by chunk, only after its
  /// chunk opened, which is what lets playback stream. Steps 4 and 5 can only be decided at the
  /// end, so when this throws, whatever `output` already received must be discarded: the item is
  /// `AVAILABLE` only once this returns.
  ///
  /// - Throws: `BlobFormatError` naming the check that failed. Whatever `input` or `output`
  ///   throws.
  public func decrypt(
    input: some BlobByteSource,
    output: some BlobByteSink,
    key: Data,
    size: Int64,
    paddedSize: Int64,
    digest: Data
  ) throws {
    try Self.checkParameters(key: key, size: size, paddedSize: paddedSize)
    guard digest.count == NyxBlob.digestSize else { throw BlobFormatError(.invalidParameters) }

    var objectDigest = SHA256()
    var header = [UInt8](repeating: 0, count: NyxBlob.headerSize)
    guard try header.withUnsafeMutableBytes({ try Self.readFully(input, into: $0) }) else {
      throw BlobFormatError(.truncated)
    }
    objectDigest.update(data: header)
    let keys = try BlobKeys.openHeader(header, key: key)

    let chunks = try NyxBlob.chunkCount(paddedSize: paddedSize)
    var sealed = [UInt8](repeating: 0, count: NyxBlob.ciphertextChunkSize)
    var contentLeft = size
    var paddingIsZero = true
    for index in 0..<chunks {
      let chunkSize = NyxBlob.chunkPlaintextSize(paddedSize: paddedSize, index: index)
      let sealedSize = chunkSize + NyxBlob.tagSize
      var plaintext = try sealed.withUnsafeMutableBytes { buffer in
        let chunk = UnsafeMutableRawBufferPointer(rebasing: buffer[..<sealedSize])
        guard try Self.readFully(input, into: chunk) else { throw BlobFormatError(.truncated) }
        objectDigest.update(bufferPointer: UnsafeRawBufferPointer(chunk))
        return try keys.open(
          index: index,
          isFinal: index == chunks - 1,
          header: header,
          sealed: UnsafeRawBufferPointer(chunk)
        )
      }
      defer { plaintext.wipe() }

      let contentInChunk = Int(min(contentLeft, Int64(chunkSize)))
      try plaintext.withUnsafeBytes { buffer in
        try output.write(UnsafeRawBufferPointer(rebasing: buffer[..<contentInChunk]))
        paddingIsZero =
          paddingIsZero
          && isAllZero(UnsafeRawBufferPointer(rebasing: buffer[contentInChunk..<chunkSize]))
      }
      contentLeft -= Int64(contentInChunk)
    }

    if try !Self.isAtEnd(input) { throw BlobFormatError(.trailingData) }
    guard constantTimeEquals(Data(objectDigest.finalize()), digest) else {
      throw BlobFormatError(.digestMismatch)
    }
    guard paddingIsZero else { throw BlobFormatError(.nonZeroPadding) }
  }

  /// Opens a stored object for random access: chunk `i` sits at `72 + i · 65 552`, so a
  /// plaintext offset maps to its chunk without an index. This is what the media player
  /// seeks through.
  ///
  /// The header and the commitment are checked here; every chunk is authenticated as it is
  /// read. The digest and the padding are not: they are whole-object checks, made by
  /// `decrypt` or `BlobVerifier` when the download completes. `source` may be a file still being
  /// downloaded.
  ///
  /// - Throws: `BlobFormatError` for invalid descriptor values or a header that fails.
  ///   `BlobEndOfDataError` if `source` does not hold the header yet.
  public func openChunkReader(
    source: some BlobRandomAccess,
    key: Data,
    size: Int64,
    paddedSize: Int64
  ) throws -> BlobChunkReader {
    try Self.checkParameters(key: key, size: size, paddedSize: paddedSize)
    var header = [UInt8](repeating: 0, count: NyxBlob.headerSize)
    try header.withUnsafeMutableBytes { try source.read(at: 0, into: $0) }
    let keys = try BlobKeys.openHeader(header, key: key)
    return try BlobChunkReader(
      source: source,
      keys: keys,
      header: header,
      size: size,
      paddedSize: paddedSize
    )
  }

  /// The descriptor values the format can hold: a 32-byte key and
  /// `0 ≤ size ≤ paddedSize ≤ 100 MiB`.
  static func checkParameters(key: Data, size: Int64, paddedSize: Int64) throws {
    guard key.count == NyxBlob.keySize, size >= 0, size <= paddedSize,
      paddedSize <= NyxBlob.maxPaddedSize
    else { throw BlobFormatError(.invalidParameters) }
  }

  /// Fills `buffer` from `input`; false if the stream ends first.
  static func readFully(
    _ input: some BlobByteSource,
    into buffer: UnsafeMutableRawBufferPointer
  ) throws -> Bool {
    var filled = 0
    while filled < buffer.count {
      let read = try input.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[filled...]))
      if read <= 0 { return false }
      precondition(read <= buffer.count - filled, "A BlobByteSource read more than it was asked")
      filled += read
    }
    return true
  }

  /// Whether `input` has ended: it is asked for one more byte.
  private static func isAtEnd(_ input: some BlobByteSource) throws -> Bool {
    var byte: UInt8 = 0
    return try withUnsafeMutableBytes(of: &byte) { try input.read(into: $0) } <= 0
  }

  private static func requireEnd(_ content: some BlobByteSource) throws {
    if try !isAtEnd(content) { throw ContentSizeMismatchError() }
  }

  /// `count` bytes from the system's secure random generator, through CryptoKit.
  private static func randomBytes(_ count: Int) -> Data {
    SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
  }
}

/// What `BlobCipher.encrypt` produced: the values the descriptor carries (`size`, `padded_size`,
/// `digest`) and the object length the upload grant is asked for (`ct_size`).
public struct EncryptedBlob: Sendable {
  public let size: Int64
  public let paddedSize: Int64
  public let ciphertextSize: Int64
  /// SHA-256 of the whole object. Stays out of `description`, the mirror and every log.
  public let digest: Data
}

extension EncryptedBlob: CustomStringConvertible, CustomReflectable {
  public var description: String {
    "EncryptedBlob(size=\(size), paddedSize=\(paddedSize), ciphertextSize=\(ciphertextSize))"
  }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: ["size": size, "paddedSize": paddedSize, "ciphertextSize": ciphertextSize],
      displayStyle: .struct
    )
  }
}

/// Random access to the chunks of one object, from `BlobCipher.openChunkReader`.
///
/// Every `readChunk(_:)` authenticates its chunk under the chunk's index and final flag, and
/// reads that chunk's bytes from the source and nothing else. Safe to use from several threads:
/// each read has buffers of its own, and the source is `Sendable`.
public struct BlobChunkReader: Sendable {
  private let source: any BlobRandomAccess
  private let keys: BlobKeys
  private let header: [UInt8]

  /// The descriptor's `size`: content beyond it is padding and is never returned.
  public let size: Int64
  public let paddedSize: Int64
  public let chunkCount: Int

  init(
    source: any BlobRandomAccess,
    keys: BlobKeys,
    header: [UInt8],
    size: Int64,
    paddedSize: Int64
  ) throws {
    self.source = source
    self.keys = keys
    self.header = header
    self.size = size
    self.paddedSize = paddedSize
    chunkCount = try NyxBlob.chunkCount(paddedSize: paddedSize)
  }

  /// The chunk holding content byte `plaintextOffset`: `⌊offset / 65 536⌋`.
  ///
  /// - Throws: `BlobArgumentError.offset` outside the content.
  public func chunkIndex(of plaintextOffset: Int64) throws -> Int {
    guard (0..<size).contains(plaintextOffset) else { throw BlobArgumentError.offset }
    return Int(plaintextOffset / Int64(NyxBlob.chunkSize))
  }

  /// The content bytes of chunk `index`: the chunk's plaintext cut at `size`, so a chunk that
  /// holds only padding gives empty data. The chunk's own plaintext is zeroed before this returns;
  /// the returned copy is the caller's to wipe.
  ///
  /// - Throws: `BlobArgumentError.chunkIndex` if the object has no chunk `index`.
  ///   `BlobEndOfDataError` if the source does not hold that chunk yet. `BlobFormatError` with
  ///   `chunkAuthentication` if the chunk does not open.
  public func readChunk(_ index: Int) throws -> Data {
    guard (0..<chunkCount).contains(index) else { throw BlobArgumentError.chunkIndex }
    let chunkSize = NyxBlob.chunkPlaintextSize(paddedSize: paddedSize, index: index)
    var sealed = [UInt8](repeating: 0, count: chunkSize + NyxBlob.tagSize)
    let offset = try NyxBlob.chunkOffset(index)
    try sealed.withUnsafeMutableBytes { try source.read(at: offset, into: $0) }

    var plaintext = try sealed.withUnsafeBytes { buffer in
      try keys.open(index: index, isFinal: index == chunkCount - 1, header: header, sealed: buffer)
    }
    defer { plaintext.wipe() }
    let contentInChunk = Int(
      min(max(size - Int64(index) * Int64(NyxBlob.chunkSize), 0), Int64(chunkSize))
    )
    return plaintext.withUnsafeBytes { buffer in
      // A copy of its own: a slice would share the storage the wipe above zeroes.
      Data(UnsafeRawBufferPointer(rebasing: buffer[..<contentInChunk]))
    }
  }
}

extension BlobChunkReader: CustomStringConvertible, CustomReflectable {
  public var description: String {
    "BlobChunkReader(size=\(size), paddedSize=\(paddedSize), chunkCount=\(chunkCount))"
  }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: ["size": size, "paddedSize": paddedSize, "chunkCount": chunkCount],
      displayStyle: .struct
    )
  }
}

/// The per-object keys derived from `K` and the header salt:
///
/// ```
/// PRK        = HKDF-Extract(salt = header.salt, IKM = K)
/// K_enc      = HKDF-Expand(PRK, info = "nyx-blob-1/enc",    L = 32)
/// commitment = HKDF-Expand(PRK, info = "nyx-blob-1/commit", L = 32)
/// ```
///
/// The salt makes `K_enc` unique per encryption even if a sender reused `K`; the commitment,
/// checked against header bytes 40–71 before any chunk is opened, means one (object, `K`) pair
/// opens to at most one plaintext, which AES-GCM alone does not promise.
struct BlobKeys: Sendable {
  /// `K_enc`, held only as a `SymmetricKey`, whose storage is CryptoKit's to clear.
  private let encryptionKey: SymmetricKey
  let commitment: Data

  func seal(
    index: Int,
    isFinal: Bool,
    header: [UInt8],
    plaintext: UnsafeRawBufferPointer
  ) throws -> AES.GCM.SealedBox {
    try AES.GCM.seal(
      plaintext,
      using: encryptionKey,
      nonce: AES.GCM.Nonce(data: NyxBlob.nonce(index: index, isFinal: isFinal)),
      authenticating: header
    )
  }

  /// Opens chunk `index` from `sealed`, its ciphertext followed by its 16-byte tag.
  ///
  /// - Throws: `BlobFormatError` with `chunkAuthentication` if the tag does not check out under
  ///   this index and flag.
  func open(
    index: Int,
    isFinal: Bool,
    header: [UInt8],
    sealed: UnsafeRawBufferPointer
  ) throws -> Data {
    let tagStart = sealed.count - NyxBlob.tagSize
    let box = try AES.GCM.SealedBox(
      nonce: AES.GCM.Nonce(data: NyxBlob.nonce(index: index, isFinal: isFinal)),
      ciphertext: UnsafeRawBufferPointer(rebasing: sealed[..<tagStart]),
      tag: UnsafeRawBufferPointer(rebasing: sealed[tagStart...])
    )
    do {
      return try AES.GCM.open(box, using: encryptionKey, authenticating: header)
    } catch CryptoKitError.authenticationFailure {
      throw BlobFormatError(.chunkAuthentication, chunkIndex: index)
    }
  }

  /// the attachments protocol step 2: the fixed fields of `header`, then its commitment under
  /// `key`, before any chunk is opened.
  static func openHeader(_ header: [UInt8], key: Data) throws -> BlobKeys {
    try NyxBlob.checkHeaderFields(header)
    let salt = Data(header[NyxBlob.saltOffset..<NyxBlob.saltOffset + NyxBlob.saltSize])
    let keys = try derive(key: key, salt: salt)
    let stated = header[
      NyxBlob.commitmentOffset..<NyxBlob.commitmentOffset + NyxBlob.commitmentSize
    ]
    guard constantTimeEquals(keys.commitment, stated) else {
      throw BlobFormatError(.commitmentMismatch)
    }
    return keys
  }

  static func derive(key: Data, salt: Data) throws -> BlobKeys {
    var prk = Hkdf.extract(salt: salt, ikm: key)
    defer { prk.wipe() }
    var encryptionKey = try Hkdf.expand(
      prk: prk,
      info: NyxBlob.infoEncryption,
      length: NyxBlob.keySize
    )
    defer { encryptionKey.wipe() }
    let commitment = try Hkdf.expand(
      prk: prk,
      info: NyxBlob.infoCommitment,
      length: NyxBlob.commitmentSize
    )
    // SymmetricKey keeps its own copy, so the derived bytes can be cleared here.
    return BlobKeys(encryptionKey: SymmetricKey(data: encryptionKey), commitment: commitment)
  }
}

extension BlobKeys: CustomStringConvertible, CustomReflectable {
  var description: String { "BlobKeys" }

  var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
