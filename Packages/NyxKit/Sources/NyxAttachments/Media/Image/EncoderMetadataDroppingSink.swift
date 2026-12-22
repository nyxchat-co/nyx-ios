import NyxBlobCrypto

/// Why `EncoderMetadataDroppingSink` refused what an encoder wrote: Android's `IOException` from
/// `IccProfileDroppingStream`, which `Bitmap.compress` turns into a failed encode.
enum EncoderOutputError: Error, Equatable {
  /// Not the format the sink expects, or a malformed segment or chunk before the picture data.
  case malformed
  /// More than `EncoderMetadataDroppingSink.maxHeaderBytes` before the picture data.
  case headerTooLong
  /// The output ended before the picture data.
  case ended
  /// More than the output's limit.
  case overLimit
}

/// Passes what the platform encoder writes to `out` without the metadata ImageIO adds to every
/// picture on its own: the iOS counterpart of nyx-android's `IccProfileDroppingStream`.
///
/// `Bitmap.compress` writes one block Android leaves out, the APP2 ICC profile of every JPEG. ImageIO
/// writes more, whatever the picture: an APP1 Exif block (its colour space and pixel size), an
/// APP13 Photoshop block (empty IPTC data and its digest) when it is given a quality, an APP2 ICC
/// profile for a picture outside sRGB, and an `eXIf` chunk (the same Exif data) in every PNG.
/// None of them is anything a viewer needs: the pictures written here are sRGB, which a JPEG
/// without a profile is taken to be and a PNG's `sRGB` chunk says. So this drops, before the
/// picture data:
///
/// - JPEG: each APP1 that starts `Exif\0\0`, APP2 that starts `ICC_PROFILE\0` and APP13 that
///   starts `Photoshop 3.0\0`. Every byte up to the end of the first SOS segment is held and walked;
///   from there on bytes pass straight through.
/// - PNG: each `eXIf` chunk. Every byte up to the first `IDAT` chunk's header is held and walked;
///   from there on bytes pass straight through.
///
/// Nothing else is changed: any other segment or chunk, and anything after the picture data starts,
/// reaches `ContainerMetadataGuard` as the encoder wrote it, so an encoder that regresses into
/// writing XMP, a comment or text is still caught there.
///
/// An output that does not start as its format does, carries a malformed segment or chunk, or holds
/// more than `maxHeaderBytes` before its picture data fails with an `EncoderOutputError`; `finish()`
/// fails one that ended before its picture data.
final class EncoderMetadataDroppingSink: BlobByteSink {
  /// The most an output may hold before its picture data: well past the encoder's tables and
  /// profile.
  static let maxHeaderBytes = 64 * 1_024

  private let format: BitmapEncoder.Format
  private let out: any BlobByteSink

  /// What came before the picture data, until it is complete; nil once it was written. ImageIO
  /// writes a whole picture in one call, so this holds all of it until then, and is zeroed once
  /// written on, or when the sink is released.
  private var held: [UInt8]? = []

  init(_ format: BitmapEncoder.Format, out: any BlobByteSink) {
    self.format = format
    self.out = out
  }

  deinit {
    held?.zeroAll()
  }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    guard held != nil else {
      try out.write(bytes)
      return
    }
    held?.append(contentsOf: bytes)
    guard let start = try held.flatMap(pictureDataStart) else {
      if let count = held?.count, count > Self.maxHeaderBytes {
        throw EncoderOutputError.headerTooLong
      }
      return
    }
    guard start <= Self.maxHeaderBytes else { throw EncoderOutputError.headerTooLong }
    // The only reference from here on, so the zeroing writes to the bytes that were held
    guard var header = held.take() else { return }
    defer { header.zeroAll() }
    switch format {
    case .jpeg: try writeWithoutJpegBlocks(header, start)
    case .png: try writeWithoutPngChunks(header, start)
    }
    try header[start...].withUnsafeBytes { try out.write($0) }
  }

  /// Where the picture data of `bytes` starts, or nil when `bytes` do not reach it yet.
  private func pictureDataStart(_ bytes: [UInt8]) throws -> Int? {
    switch format {
    case .jpeg: try Self.firstScanEnd(bytes)
    case .png: try Self.firstImageDataStart(bytes)
    }
  }

  /// Throws when the output ended before its picture data.
  func finish() throws {
    if held != nil { throw EncoderOutputError.ended }
  }

  // MARK: - JPEG

  private static let soi: UInt8 = 0xD8
  private static let sos: UInt8 = 0xDA
  private static let app1: UInt8 = 0xE1
  private static let app2: UInt8 = 0xE2
  private static let app13: UInt8 = 0xED

  /// The identifiers the blocks ImageIO adds start with, NUL included, by their marker.
  private static let droppedJpegBlocks: [UInt8: [UInt8]] = [
    app1: Array("Exif\0\0".utf8),
    app2: Array("ICC_PROFILE\0".utf8),
    app13: Array("Photoshop 3.0\0".utf8),
  ]

  /// Where the first SOS segment of `bytes` ends, or nil when `bytes` do not reach it yet.
  private static func firstScanEnd(_ bytes: [UInt8]) throws -> Int? {
    guard bytes.count >= 2 else { return nil }
    guard bytes[0] == 0xFF, bytes[1] == soi else { throw EncoderOutputError.malformed }
    var position = 2
    while true {
      guard position + 4 <= bytes.count else { return nil }
      guard bytes[position] == 0xFF else { throw EncoderOutputError.malformed }
      let marker = bytes[position + 1]
      let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
      guard length >= 2, marker != 0xFF else { throw EncoderOutputError.malformed }
      let end = position + 2 + length
      guard end <= bytes.count else { return nil }
      if marker == sos { return end }
      position = end
    }
  }

  /// Writes SOI and every segment of `bytes` up to `end`, except the blocks ImageIO adds.
  private func writeWithoutJpegBlocks(_ bytes: [UInt8], _ end: Int) throws {
    try bytes[0..<2].withUnsafeBytes { try out.write($0) }
    var position = 2
    while position < end {
      let marker = bytes[position + 1]
      let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
      let segmentEnd = position + 2 + length
      let dropped =
        Self.droppedJpegBlocks[marker].map {
          Self.starts(bytes, at: position + 4, with: $0, limit: segmentEnd)
        } ?? false
      if !dropped { try bytes[position..<segmentEnd].withUnsafeBytes { try out.write($0) } }
      position = segmentEnd
    }
  }

  // MARK: - PNG

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let imageData = Array("IDAT".utf8)
  private static let exifChunk = Array("eXIf".utf8)

  /// A chunk's length and type, and its CRC.
  private static let chunkHeaderSize = 8
  private static let chunkCrcSize = 4

  /// PNG's own limit on a chunk length, 2^31 − 1.
  private static let maxChunkLength = 0x7FFF_FFFF

  /// Where the first `IDAT` chunk of `bytes` starts, or nil when `bytes` do not reach its header
  /// yet.
  private static func firstImageDataStart(_ bytes: [UInt8]) throws -> Int? {
    guard bytes.count >= pngSignature.count else { return nil }
    guard bytes.starts(with: pngSignature) else { throw EncoderOutputError.malformed }
    var position = pngSignature.count
    while true {
      guard position + chunkHeaderSize <= bytes.count else { return nil }
      let length = chunkLength(bytes, position)
      guard length <= maxChunkLength else { throw EncoderOutputError.malformed }
      if starts(bytes, at: position + 4, with: imageData, limit: position + chunkHeaderSize) {
        return position
      }
      let end = position + chunkHeaderSize + length + chunkCrcSize
      guard end <= bytes.count else { return nil }
      position = end
    }
  }

  /// Writes the signature and every chunk of `bytes` up to `end`, except `eXIf`.
  private func writeWithoutPngChunks(_ bytes: [UInt8], _ end: Int) throws {
    try bytes[0..<Self.pngSignature.count].withUnsafeBytes { try out.write($0) }
    var position = Self.pngSignature.count
    while position < end {
      let chunkEnd =
        position + Self.chunkHeaderSize + Self.chunkLength(bytes, position) + Self.chunkCrcSize
      let dropped = Self.starts(
        bytes, at: position + 4, with: Self.exifChunk, limit: position + Self.chunkHeaderSize)
      if !dropped { try bytes[position..<chunkEnd].withUnsafeBytes { try out.write($0) } }
      position = chunkEnd
    }
  }

  private static func chunkLength(_ bytes: [UInt8], _ position: Int) -> Int {
    Int(bytes[position]) << 24 | Int(bytes[position + 1]) << 16 | Int(bytes[position + 2]) << 8
      | Int(bytes[position + 3])
  }

  // MARK: - Bytes

  private static func starts(_ bytes: [UInt8], at index: Int, with prefix: [UInt8], limit: Int)
    -> Bool
  {
    index + prefix.count <= limit && bytes[index..<index + prefix.count].elementsEqual(prefix)
  }
}
