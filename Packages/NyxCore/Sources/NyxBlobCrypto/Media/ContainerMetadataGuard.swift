import Foundation

/// What `ContainerMetadataGuard` found in a file the app produced.
public enum GuardResult: Equatable, Sendable {
  /// Nothing but what the format needs to show the picture.
  case clean

  /// Something that must not leave the device: `found` names a segment (`APP1`, `COM`), a chunk
  /// (`tEXt`), a box (`udta`) or a structural problem, never a value from it.
  case rejected(found: String)
}

/// The last check on a file the app produced, before it is encrypted
/// (`docs/protocols/attachments.md`, "On the device", "Guard before encryption"): nyx-android's
/// `data/attachments/media/ContainerMetadataGuard.kt`, rule for rule. A rejection means the encoder
/// or its configuration regressed: the item is not sent, in any conversation kind.
///
/// Images (`checkImage`):
/// - **JPEG.** Every marker from SOI to EOI is walked, the entropy-coded data of each scan skipped
///   (stuffed `FF 00` bytes and the restart markers stay inside it). Only SOI, APP0, DQT,
///   SOF0–SOF15, DHT, DRI, SOS and EOI may appear, and APP0 only as the bare 14-byte JFIF header
///   with no thumbnail. Any APP1–APP15, COM or other marker is a rejection, wherever it sits, and
///   so is anything after EOI, a stream that ends first, and one with no frame or no scan.
/// - **PNG.** Every chunk from IHDR to IEND is walked: `tEXt`, `iTXt`, `zTXt`, `eXIf` and `tIME`
///   are rejections, and so is a first chunk other than IHDR, anything after IEND and a stream that
///   ends first.
/// - Anything else is a rejection.
///
/// Voice notes and video (`checkMp4`) are walked box by box (`Mp4Check`): the creation and
/// modification times of mvhd and of every track's tkhd and mdhd must be zero, no `udta`, `meta`
/// or `uuid` box may sit anywhere, and a `free` or `skip` box holds zeros only.
///
/// It reads headers, lengths and padding only and holds nothing in proportion to the file: the
/// largest buffer is a JPEG APP0 segment's payload, which its 16-bit length keeps under 64 KiB.
public enum ContainerMetadataGuard {
  /// Reads the box tree of the file at `url`; see `Mp4Check`. A file that cannot be opened or
  /// read is `rejected(found: "unreadable")`, and one that ends inside a box `"truncated"`.
  public static func checkMp4(fileAt url: URL) -> GuardResult {
    do {
      return try Mp4Check(file: MediaFile(readingFrom: url)).run()
    } catch let refusal as Mp4Refusal {
      return .rejected(found: refusal.found)
    } catch is MediaEndOfFileError {
      return .rejected(found: "truncated")
    } catch {
      return .rejected(found: "unreadable")
    }
  }

  public static func checkImage(_ bytes: [UInt8]) -> GuardResult {
    checkImage(Data(bytes))
  }

  public static func checkImage(_ data: Data) -> GuardResult {
    checkImage(DataByteSource(data))
  }

  /// Reads the file at `url` to its end.
  ///
  /// - Throws: the error of opening the file; a failure to read it is
  ///   `rejected(found: "unreadable")`.
  public static func checkImage(fileAt url: URL) throws -> GuardResult {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    return checkImage(FileByteSource(handle))
  }

  /// Reads `input` to its end; the caller closes it. A failing read is
  /// `rejected(found: "unreadable")`, and an input that ends early `"truncated"`.
  public static func checkImage(_ input: any BlobByteSource) -> GuardResult {
    let stream = ImageInput(input)
    do {
      let first = try stream.read()
      let second = try stream.read()
      if first == 0xFF && second == Int(soi) { return try checkJpeg(stream) }
      if first == Int(pngSignature[0]) && second == Int(pngSignature[1]) {
        return try checkPng(stream)
      }
      return .rejected(found: "not a JPEG or a PNG")
    } catch ImageReadError.ended {
      return .rejected(found: "truncated")
    } catch {
      return .rejected(found: "unreadable")
    }
  }

  // MARK: - JPEG

  private static let soi: UInt8 = 0xD8
  private static let eoi: UInt8 = 0xD9
  private static let sos: UInt8 = 0xDA
  private static let dqt: UInt8 = 0xDB
  private static let dri: UInt8 = 0xDD
  private static let dht: UInt8 = 0xC4
  private static let app0: UInt8 = 0xE0
  private static let com: UInt8 = 0xFE

  /// The JFIF APP0 payload: "JFIF\0", version, units, two densities, and a 0 x 0 thumbnail.
  private static let jfifPayloadSize = 14
  private static let jfifIdentifier: [UInt8] = [0x4A, 0x46, 0x49, 0x46, 0x00]

  /// After SOI: walks every marker, and the entropy-coded data after each SOS, to EOI.
  private static func checkJpeg(_ stream: ImageInput) throws -> GuardResult {
    var frame = false
    var scan = false
    var marker = try nextMarker(stream)
    while true {
      switch marker {
      case eoi:
        if try stream.read() != -1 { return .rejected(found: "data after EOI") }
        return frame && scan ? .clean : .rejected(found: "no picture")
      case sos:
        if !frame { return .rejected(found: "scan before frame") }
        try skipSegment(stream)
        scan = true
        marker = try markerAfterScan(stream)
        continue
      case app0:
        if try !isBareJfif(stream) { return .rejected(found: "APP0") }
      case dqt, dht, dri:
        try skipSegment(stream)
      case _ where isStartOfFrame(marker):
        frame = true
        try skipSegment(stream)
      default:
        return .rejected(found: nameOf(marker))
      }
      marker = try nextMarker(stream)
    }
  }

  /// The marker that starts the next segment: `FF`, any fill bytes, then the marker.
  private static func nextMarker(_ stream: ImageInput) throws -> UInt8 {
    // Android's IOException("No marker")
    guard try stream.readByte() == 0xFF else { throw ImageReadError.malformed }
    var marker = try stream.readByte()
    while marker == 0xFF { marker = try stream.readByte() }
    return marker
  }

  /// Skips a scan's entropy-coded data and returns the marker that ends it.
  private static func markerAfterScan(_ stream: ImageInput) throws -> UInt8 {
    while true {
      if try stream.readByte() != 0xFF { continue }
      var next = try stream.readByte()
      while next == 0xFF { next = try stream.readByte() }
      // A stuffed zero and the restart markers belong to the scan
      if next == 0x00 || (rst0...rst7).contains(next) { continue }
      return next
    }
  }

  private static let rst0: UInt8 = 0xD0
  private static let rst7: UInt8 = 0xD7

  private static func skipSegment(_ stream: ImageInput) throws {
    let length = try segmentLength(stream)
    try stream.skipFully(Int64(length - 2))
  }

  private static func segmentLength(_ stream: ImageInput) throws -> Int {
    let length = Int(try stream.readByte()) << 8 | Int(try stream.readByte())
    // Android's IOException("Bad segment length")
    guard length >= 2 else { throw ImageReadError.malformed }
    return length
  }

  /// Reads an APP0 segment: whether it is exactly the JFIF header with no thumbnail.
  private static func isBareJfif(_ stream: ImageInput) throws -> Bool {
    let length = try segmentLength(stream)
    // At most 65 533 bytes: the length is 16 bits.
    let payload = try stream.readFully(length - 2)
    guard payload.count == jfifPayloadSize else { return false }
    guard payload.starts(with: jfifIdentifier) else { return false }
    // The thumbnail's width and height
    return payload[12] == 0 && payload[13] == 0
  }

  /// SOF0–SOF15, except DHT (C4), JPG (C8) and DAC (CC), which share the range.
  private static func isStartOfFrame(_ marker: UInt8) -> Bool {
    (0xC0...0xCF).contains(marker) && marker != dht && marker != 0xC8 && marker != 0xCC
  }

  /// `APP1` to `APP15`, `COM`, or `FF` and the marker in upper-case hexadecimal without a leading
  /// zero, as Android's `Integer.toHexString` writes it (`FF1` for TEM).
  private static func nameOf(_ marker: UInt8) -> String {
    switch marker {
    case 0xE1...0xEF: "APP\(marker - app0)"
    case com: "COM"
    default: "FF" + String(marker, radix: 16, uppercase: true)
    }
  }

  // MARK: - PNG

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  private static let forbiddenChunks: Set<String> = ["tEXt", "iTXt", "zTXt", "eXIf", "tIME"]

  /// After the signature's first two bytes: walks every chunk to IEND.
  private static func checkPng(_ stream: ImageInput) throws -> GuardResult {
    for index in 2..<pngSignature.count {
      if try stream.readByte() != pngSignature[index] { return .rejected(found: "not a PNG") }
    }
    var first = true
    while true {
      let header = try stream.readFully(chunkHeaderSize)
      let length = header[0..<4].reduce(Int64(0)) { $0 << 8 | Int64($1) }
      if length > maxChunkLength || !header[4..<chunkHeaderSize].allSatisfy(isAsciiLetter) {
        return .rejected(found: "malformed chunk")
      }
      let type = String(decoding: header[4..<chunkHeaderSize], as: UTF8.self)
      if first && type != "IHDR" { return .rejected(found: "no IHDR") }
      first = false
      if forbiddenChunks.contains(type) { return .rejected(found: type) }
      // The data and the CRC
      try stream.skipFully(length + 4)
      if type == "IEND" {
        return try stream.read() == -1 ? .clean : .rejected(found: "data after IEND")
      }
    }
  }

  /// A chunk's length and type.
  private static let chunkHeaderSize = 8

  /// PNG's own limit on a chunk length, 2^31 − 1.
  private static let maxChunkLength: Int64 = 0x7FFF_FFFF

  private static func isAsciiLetter(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }
}

/// Why a read of an image stopped early, as nyx-android's `checkImage` tells its exceptions apart.
private enum ImageReadError: Error {
  /// The input ended first: Android's `EOFException`, "truncated".
  case ended
  /// No marker where one must start, or a segment length under 2: Android's other
  /// `IOException`s, "unreadable", as a failing input is.
  case malformed
}

/// An image read in order through a buffer of 16 KiB: nyx-android's `BufferedInputStream` over
/// the input, with its `readByte`, `readFully` and `skipFully`.
private final class ImageInput {
  private static let bufferSize = 16 * 1_024

  private let source: any BlobByteSource
  private var buffer = [UInt8](repeating: 0, count: bufferSize)
  private var position = 0
  private var filled = 0
  private var ended = false

  init(_ source: any BlobByteSource) {
    self.source = source
  }

  /// The next byte, or -1 at the end of the input.
  func read() throws -> Int {
    guard try available() else { return -1 }
    let byte = buffer[position]
    position += 1
    return Int(byte)
  }

  /// The next byte.
  ///
  /// - Throws: `ImageReadError.ended` at the end of the input.
  func readByte() throws -> UInt8 {
    guard try available() else { throw ImageReadError.ended }
    let byte = buffer[position]
    position += 1
    return byte
  }

  /// The next `count` bytes.
  ///
  /// - Throws: `ImageReadError.ended` when the input ends first.
  func readFully(_ count: Int) throws -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count)
    while bytes.count < count {
      guard try available() else { throw ImageReadError.ended }
      let take = min(count - bytes.count, filled - position)
      bytes += buffer[position..<position + take]
      position += take
    }
    return bytes
  }

  /// Passes over the next `count` bytes.
  ///
  /// - Throws: `ImageReadError.ended` when the input ends first.
  func skipFully(_ count: Int64) throws {
    var left = count
    while left > 0 {
      guard try available() else { throw ImageReadError.ended }
      let take = Int(min(left, Int64(filled - position)))
      position += take
      left -= Int64(take)
    }
  }

  /// Whether a byte is buffered, reading more from the input when none is.
  private func available() throws -> Bool {
    if position < filled { return true }
    if ended { return false }
    let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
    position = 0
    filled = count
    if count == 0 { ended = true }
    return count > 0
  }
}
