import Foundation
import NyxBlobCrypto
import NyxProtocol

/// An animated image as it is sent: `bytes` rewritten without metadata, its `mediaType` and canvas
/// size.
///
/// It owns its bytes, which `wipe()` zeroes in place; the holder wipes them when it is done.
public final class SanitizedAnimation: @unchecked Sendable {
  public private(set) var bytes: [UInt8]
  public let mediaType: String
  public let width: Int
  public let height: Int

  init(bytes: [UInt8], mediaType: String, width: Int, height: Int) {
    self.bytes = bytes
    self.mediaType = mediaType
    self.width = width
    self.height = height
  }

  /// Overwrites every byte with zero, through `memset_s`, which the compiler may not drop.
  public func wipe() {
    AnimatedImageSanitizer.zero(&bytes)
    bytes = []
  }
}

/// Rewrites an animated GIF, WebP or APNG to the parts a decoder needs (`attachments.md`,
/// "Animated images"): nyx-android's `AnimatedImageSanitizer`, rule for rule. Nothing is decoded
/// or re-encoded: chunks and blocks that stay are copied byte for byte, the rest are left out.
///
/// - GIF: the header, the logical screen, the colour tables, graphic control extensions, image
///   descriptors with their data, the `NETSCAPE2.0` loop extension and the trailer. Comment,
///   plain-text and every other application extension go.
/// - WebP: `VP8X` (its ICC, EXIF and XMP flags cleared), `ANIM`, `ANMF` (reduced to its `ALPH`,
///   `VP8` and `VP8L` parts), `ALPH`, `VP8` and `VP8L`. `EXIF`, `XMP ` and `ICCP` go.
/// - APNG: `IHDR`, `acTL`, `fcTL`, `fdAT`, `IDAT`, `PLTE`, `tRNS` and `IEND`. Every other chunk
///   goes.
///
/// Every kept part is written in its canonical form, and the rules are those of navia's
/// `blob/animated.rs`. A structure that is malformed, a frame outside its canvas, or a canvas over
/// 16 384 px a side or 50 MP, gives nil.
public enum AnimatedImageSanitizer {
  private static let maxSide = 16_384
  private static let maxPixels = 50_000_000

  /// `bytes` sniffed as GIF, WebP or PNG and rewritten; nil when it is none of them or breaks off.
  public static func sanitize(_ bytes: [UInt8], claimedMediaType: String? = nil)
    -> SanitizedAnimation?
  {
    var rewritten: (bytes: [UInt8], size: (Int, Int), mediaType: String)?
    switch MediaSniffer.sniff(bytes, length: bytes.count) {
    case .gif: rewritten = gif(bytes).map { ($0.0, $0.1, AnimatedImageTypes.gif) }
    case .webp: rewritten = webp(bytes).map { ($0.0, $0.1, AnimatedImageTypes.webp) }
    case .png: rewritten = png(bytes).map { ($0.0, $0.1, AnimatedImageTypes.apng) }
    default: rewritten = nil
    }
    guard var rewritten else { return nil }
    let (width, height) = rewritten.size
    guard claimedMediaType == nil || claimedMediaType == rewritten.mediaType,
      (1...maxSide).contains(width), (1...maxSide).contains(height),
      width * height <= maxPixels
    else {
      zero(&rewritten.bytes)
      return nil
    }
    return SanitizedAnimation(
      bytes: rewritten.bytes, mediaType: rewritten.mediaType, width: width, height: height)
  }

  /// Overwrites every byte of `bytes` with zero, through `memset_s`, which the compiler may not drop.
  static func zero(_ bytes: inout [UInt8]) {
    bytes.withUnsafeMutableBytes { buffer in
      guard let base = buffer.baseAddress, buffer.count > 0 else { return }
      _ = memset_s(base, buffer.count, 0, buffer.count)
    }
  }

  // MARK: - GIF

  private static let gifHeaderSize = 13
  private static let gifImageDescriptorSize = 10
  private static let gifImage: UInt8 = 0x2C
  private static let gifExtension: UInt8 = 0x21
  private static let gifTrailer: UInt8 = 0x3B
  private static let gifGraphicControl: UInt8 = 0xF9
  private static let gifApplication: UInt8 = 0xFF
  private static let gifApplicationIdSize = 11
  private static let gifGraphicControlSize = 8
  private static let gifLoopExtensionSize = 19
  private static let gifLoopId = Array("NETSCAPE2.0".utf8)

  private static func gif(_ bytes: [UInt8]) -> ([UInt8], (Int, Int))? {
    let length = bytes.count
    guard length >= gifHeaderSize else { return nil }
    let width = littleEndian16(bytes, 6)
    let height = littleEndian16(bytes, 8)
    var position = gifHeaderSize + colourTableSize(bytes[10])
    guard position <= length else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(length)
    out.append(contentsOf: bytes[0..<position])
    var finished = false
    defer { if !finished { zero(&out) } }

    var frames = 0
    while position < length {
      switch bytes[position] {
      case gifTrailer:
        guard frames > 0 else { return nil }
        out.append(gifTrailer)
        finished = true
        return (out, (width, height))
      case gifImage:
        guard position + gifImageDescriptorSize < length else { return nil }
        guard littleEndian16(bytes, position + 1) + littleEndian16(bytes, position + 5) <= width,
          littleEndian16(bytes, position + 3) + littleEndian16(bytes, position + 7) <= height
        else { return nil }
        let dataStart =
          position + gifImageDescriptorSize + colourTableSize(bytes[position + 9]) + 1
        guard let end = afterGifSubBlocks(bytes, dataStart) else { return nil }
        out.append(contentsOf: bytes[position..<end])
        position = end
        frames += 1
      case gifExtension:
        guard position + 2 < length else { return nil }
        let label = bytes[position + 1]
        guard let end = afterGifSubBlocks(bytes, position + 2) else { return nil }
        if label == gifGraphicControl {
          guard end - position == gifGraphicControlSize, bytes[position + 2] == 4 else {
            return nil
          }
          out.append(contentsOf: bytes[position..<(position + 3)])
          out.append(bytes[position + 3] & 0x1F)
          out.append(contentsOf: bytes[(position + 4)..<end])
        } else if label == gifApplication && isLoopExtension(bytes, position, end) {
          out.append(contentsOf: bytes[position..<end])
        }
        position = end
      default:
        return nil
      }
    }
    return nil
  }

  private static func isLoopExtension(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Bool {
    guard end - start == gifLoopExtensionSize, Int(bytes[start + 2]) == gifApplicationIdSize
    else { return false }
    let subBlock = start + 3 + gifApplicationIdSize
    return bytes[subBlock] == 3 && bytes[subBlock + 1] == 1
      && bytes[(start + 3)..<(start + 3 + gifLoopId.count)].elementsEqual(gifLoopId)
  }

  private static func colourTableSize(_ packed: UInt8) -> Int {
    packed & 0x80 != 0 ? 3 << (Int(packed & 0x07) + 1) : 0
  }

  /// Where the sub-blocks that start at `start` end, past their zero-length terminator; nil when
  /// they break off.
  private static func afterGifSubBlocks(_ bytes: [UInt8], _ start: Int) -> Int? {
    var position = start
    while position < bytes.count {
      let size = Int(bytes[position])
      position += 1 + size
      if size == 0 { return position <= bytes.count ? position : nil }
    }
    return nil
  }

  private static func littleEndian16(_ bytes: [UInt8], _ at: Int) -> Int {
    Int(bytes[at]) | Int(bytes[at + 1]) << 8
  }

  // MARK: - WebP

  private static let riffHeaderSize = 12
  private static let chunkHeaderSize = 8
  private static let vp8xPayloadSize = 10
  private static let vp8xKeptFlags: UInt8 = 0x10 | 0x02
  private static let animPayloadSize = 6
  private static let anmfHeaderSize = 16
  private static let anmfKeptFlags: UInt8 = 0x03
  private static let webpFrameParts: Set<String> = ["ALPH", "VP8 ", "VP8L"]

  private static func webp(_ bytes: [UInt8]) -> ([UInt8], (Int, Int))? {
    let length = bytes.count
    guard length >= riffHeaderSize + chunkHeaderSize else { return nil }
    let riffEnd = min(length, 8 + littleEndian32(bytes, 4))
    var body: [UInt8] = []
    body.reserveCapacity(length)
    defer { zero(&body) }
    var canvas: (Int, Int)?
    var animation = false
    var frames = 0
    var stills = 0

    var position = riffHeaderSize
    while position + chunkHeaderSize <= riffEnd {
      let type = ascii(bytes, position)
      let size = littleEndian32(bytes, position + 4)
      let payload = position + chunkHeaderSize
      guard payload + size <= riffEnd else { return nil }
      switch type {
      case "VP8X":
        guard canvas == nil, body.isEmpty, size == vp8xPayloadSize else { return nil }
        canvas = (littleEndian24(bytes, payload + 4) + 1, littleEndian24(bytes, payload + 7) + 1)
        writeRiffHeader(&body, type, size)
        body.append(bytes[payload] & vp8xKeptFlags)
        body.append(contentsOf: [0, 0, 0])
        body.append(contentsOf: bytes[(payload + 4)..<(payload + vp8xPayloadSize)])
      case "ANIM":
        guard !animation, canvas != nil, size == animPayloadSize else { return nil }
        animation = true
        writeRiffChunk(&body, type, bytes[payload..<(payload + size)])
      case "ALPH":
        writeRiffChunk(&body, type, bytes[payload..<(payload + size)])
      case "ANMF":
        guard let canvas, var frame = webpFrame(bytes, payload, size, canvas) else { return nil }
        writeRiffChunk(&body, type, frame[...])
        zero(&frame)
        frames += 1
      case "VP8 ", "VP8L":
        if canvas == nil {
          guard let picture = pictureSize(bytes, payload, size, type) else { return nil }
          canvas = picture
        }
        writeRiffChunk(&body, type, bytes[payload..<(payload + size)])
        stills += 1
      default:
        break
      }
      position = payload + size + (size & 1)
    }
    guard let size = canvas,
      stills <= 1, !(stills == 1 && frames > 0), stills + frames > 0
    else { return nil }
    var out = Array("RIFF".utf8)
    out.reserveCapacity(body.count + riffHeaderSize)
    out.append(contentsOf: littleEndian32Bytes(4 + body.count))
    out.append(contentsOf: Array("WEBP".utf8))
    out.append(contentsOf: body)
    return (out, size)
  }

  /// An `ANMF` payload reduced to its 16-byte header and its `webpFrameParts`, in a frame inside
  /// `canvas`; nil when its parts break off or it has not one bitstream.
  private static func webpFrame(
    _ bytes: [UInt8], _ payload: Int, _ size: Int, _ canvas: (Int, Int)
  ) -> [UInt8]? {
    guard size >= anmfHeaderSize else { return nil }
    let x = 2 * littleEndian24(bytes, payload)
    let y = 2 * littleEndian24(bytes, payload + 3)
    let width = littleEndian24(bytes, payload + 6) + 1
    let height = littleEndian24(bytes, payload + 9) + 1
    guard x + width <= canvas.0, y + height <= canvas.1 else { return nil }
    var bitstreams = 0
    var alphas = 0
    var out: [UInt8] = []
    out.reserveCapacity(size)
    var finished = false
    defer { if !finished { zero(&out) } }
    out.append(contentsOf: bytes[payload..<(payload + anmfHeaderSize - 1)])
    out.append(bytes[payload + anmfHeaderSize - 1] & anmfKeptFlags)
    var position = payload + anmfHeaderSize
    let end = payload + size
    while position + chunkHeaderSize <= end {
      let type = ascii(bytes, position)
      let partSize = littleEndian32(bytes, position + 4)
      let partPayload = position + chunkHeaderSize
      guard partPayload + partSize <= end else { return nil }
      if webpFrameParts.contains(type) {
        if type == "ALPH" { alphas += 1 } else { bitstreams += 1 }
        writeRiffChunk(&out, type, bytes[partPayload..<(partPayload + partSize)])
      }
      position = partPayload + partSize + (partSize & 1)
    }
    guard bitstreams == 1, alphas <= 1 else { return nil }
    finished = true
    return out
  }

  /// The size a plain `VP8 ` or `VP8L` picture names, for a file with no `VP8X`.
  private static func pictureSize(_ bytes: [UInt8], _ payload: Int, _ size: Int, _ type: String)
    -> (Int, Int)?
  {
    if type == "VP8L", size >= 5, bytes[payload] == 0x2F {
      let bits = littleEndian32(bytes, payload + 1)
      return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
    }
    if type == "VP8 ", size >= 10, bytes[payload + 3] == 0x9D, bytes[payload + 4] == 0x01,
      bytes[payload + 5] == 0x2A
    {
      return (
        littleEndian16(bytes, payload + 6) & 0x3FFF, littleEndian16(bytes, payload + 8) & 0x3FFF
      )
    }
    return nil
  }

  private static func writeRiffHeader(_ out: inout [UInt8], _ type: String, _ size: Int) {
    out.append(contentsOf: Array(type.utf8))
    out.append(contentsOf: littleEndian32Bytes(size))
  }

  private static func writeRiffChunk(
    _ out: inout [UInt8], _ type: String, _ payload: ArraySlice<UInt8>
  ) {
    writeRiffHeader(&out, type, payload.count)
    out.append(contentsOf: payload)
    if payload.count % 2 == 1 { out.append(0) }
  }

  private static func ascii(_ bytes: [UInt8], _ at: Int) -> String {
    String(decoding: bytes[at..<(at + 4)], as: UTF8.self)
  }

  private static func littleEndian32(_ bytes: [UInt8], _ at: Int) -> Int {
    Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
  }

  private static func littleEndian24(_ bytes: [UInt8], _ at: Int) -> Int {
    littleEndian16(bytes, at) | Int(bytes[at + 2]) << 16
  }

  private static func littleEndian32Bytes(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
  }

  // MARK: - APNG

  private static let pngSignatureSize = 8
  private static let pngChunkOverhead = 12
  private static let pngIhdrSize = 13
  private static let pngActlSize = 8
  private static let pngFctlSize = 26
  private static let pngMaxChunk = 0x7FFF_FFFF
  private static let pngKept: Set<String> = [
    "IHDR", "acTL", "fcTL", "fdAT", "IDAT", "PLTE", "tRNS", "IEND",
  ]

  /// An APNG rewritten; nil for a PNG without an `acTL`, which is a still, and for a structure
  /// that breaks off.
  private static func png(_ bytes: [UInt8]) -> ([UInt8], (Int, Int))? {
    let length = bytes.count
    guard length >= pngSignatureSize + pngChunkOverhead + pngIhdrSize else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(length)
    out.append(contentsOf: bytes[0..<pngSignatureSize])
    var finished = false
    defer { if !finished { zero(&out) } }
    var size: (Int, Int)?
    var control = false
    var data = false
    var position = pngSignatureSize
    while position + pngChunkOverhead <= length {
      let chunkLength = bigEndian32(bytes, position)
      let type = ascii(bytes, position + 4)
      let end = position + pngChunkOverhead + chunkLength
      guard end <= length, chunkLength <= pngMaxChunk else { return nil }
      if size == nil && type != "IHDR" { return nil }
      switch type {
      case "IHDR":
        guard size == nil, chunkLength == pngIhdrSize else { return nil }
        size = (bigEndian32(bytes, position + 8), bigEndian32(bytes, position + 12))
      case "acTL":
        guard !data, !control, chunkLength == pngActlSize else { return nil }
        control = true
      case "fcTL":
        guard chunkLength == pngFctlSize, let size else { return nil }
        let at = position + 8
        guard bigEndian32(bytes, at + 12) + bigEndian32(bytes, at + 4) <= size.0,
          bigEndian32(bytes, at + 16) + bigEndian32(bytes, at + 8) <= size.1
        else { return nil }
      case "IDAT":
        data = true
      case "IEND":
        guard chunkLength == 0 else { return nil }
      default:
        break
      }
      if pngKept.contains(type) { out.append(contentsOf: bytes[position..<end]) }
      if type == "IEND" {
        guard control, data, let size else { return nil }
        finished = true
        return (out, size)
      }
      position = end
    }
    return nil
  }

  private static func bigEndian32(_ bytes: [UInt8], _ at: Int) -> Int {
    Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
  }
}
