import CoreGraphics
import Foundation
import ImageIO

/// Images built in the tests: real JPEG and PNG from the platform encoder, and the metadata a camera
/// or an editor adds to them, written byte by byte so each test knows exactly what the source
/// carries. The port of nyx-android's test `data/attachments/media/TestImages.kt`, builder for
/// builder; where Android encodes a `Bitmap` with `Bitmap.compress`, this encodes a `TestBitmap`
/// with ImageIO, which writes metadata blocks of its own (an Exif APP1, an APP13 and, outside sRGB,
/// an ICC profile in a JPEG; an `eXIf` chunk in a PNG), and a WebP is written by `TestWebp`, since
/// ImageIO has no WebP encoder.
public enum TestImages {
  /// ARGB colour ints, as Android's `Color` holds them.
  public enum Color {
    public static let blue: UInt32 = 0xFF00_00FF
    public static let red: UInt32 = 0xFFFF_0000
    public static let green: UInt32 = 0xFF00_FF00
    public static let transparent: UInt32 = 0

    /// `Color.alpha(pixel)`.
    public static func alphaChannel(_ pixel: UInt32) -> Int { Int(pixel >> 24) }
    /// `Color.red(pixel)`.
    public static func redChannel(_ pixel: UInt32) -> Int { Int(pixel >> 16 & 0xFF) }
    /// `Color.green(pixel)`.
    public static func greenChannel(_ pixel: UInt32) -> Int { Int(pixel >> 8 & 0xFF) }
    /// `Color.blue(pixel)`.
    public static func blueChannel(_ pixel: UInt32) -> Int { Int(pixel & 0xFF) }
  }

  /// `Bitmap.CompressFormat`, with `webp` for `WEBP_LOSSY`: here a lossless WebP (`TestWebp`).
  public enum Format {
    case jpeg
    case png
    case webp
  }

  /// EXIF orientation 6: the stored image is shown turned 90° clockwise.
  public static let orientationRotate90 = 6

  public static let userComment = "Taken at home"

  private static let pngSignatureSize = 8

  /// The end of a PNG's IHDR chunk: the signature, then length, type, 13 bytes of data and the CRC.
  private static let pngAfterIhdr = 8 + 4 + 4 + 13 + 4

  /// `bitmap` written by the platform encoder as `format`, at `quality` for a JPEG, tagged with
  /// `colorSpace` (sRGB when nil), whose values it takes as they are. A WebP is `TestWebp`'s.
  public static func encode(
    _ bitmap: TestBitmap,
    _ format: Format,
    quality: Int = 90,
    colorSpace: CGColorSpace? = nil
  ) -> [UInt8] {
    let type: String
    var properties: [CFString: Any] = [:]
    switch format {
    case .webp:
      return TestWebp.lossless(bitmap)
    case .jpeg:
      type = "public.jpeg"
      properties[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100
    case .png:
      type = "public.png"
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
      preconditionFailure("No ImageIO encoder for \(type)")
    }
    CGImageDestinationAddImage(
      destination, bitmap.cgImage(colorSpace: colorSpace), properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      preconditionFailure("ImageIO could not write \(type)")
    }
    return [UInt8](data as Data)
  }

  /// `bytes` decoded as `BitmapFactory.decodeByteArray` decodes them: the first image as stored,
  /// without its EXIF orientation; nil when ImageIO cannot read it.
  public static func decode(_ bytes: [UInt8]) -> TestBitmap? {
    guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return TestBitmap(image)
  }

  /// A `width` × `height` bitmap of `color`, with `corner` in the `cornerSize` × `cornerSize`
  /// pixels at the top left.
  public static func cornered(
    _ width: Int,
    _ height: Int,
    _ color: UInt32,
    _ corner: UInt32,
    cornerSize: Int = 16
  ) -> TestBitmap {
    var bitmap = TestBitmap(width: width, height: height, color: color)
    bitmap.fill(corner, x: 0, y: 0, width: cornerSize, height: cornerSize)
    return bitmap
  }

  /// A `width` × `height` opaque bitmap whose colour runs smoothly from corner to corner, as a
  /// photo's sky does.
  public static func gradient(_ width: Int, _ height: Int) -> TestBitmap {
    var bitmap = TestBitmap(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        let red = UInt32(x * 255 / width)
        let green = UInt32(y * 255 / height)
        bitmap.setPixel(x, y, 0xFF00_0000 | red << 16 | green << 8 | 0x80)
      }
    }
    return bitmap
  }

  /// A `width` × `height` opaque bitmap of random pixels, which no JPEG compresses well: the pixels
  /// `java.util.Random(seed).nextInt(0x1000000)` gives Android's test, one by one.
  public static func noise(_ width: Int, _ height: Int, seed: Int = 1) -> TestBitmap {
    var random = JavaRandom(seed: Int64(seed))
    var bitmap = TestBitmap(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width { bitmap.setPixel(x, y, 0xFF00_0000 | random.nextInt24()) }
    }
    return bitmap
  }

  /// A JPEG of `bitmap` carrying what a camera adds: an Exif APP1 with `orientation`, GPS, a
  /// comment and a thumbnail, an XMP APP1 and a COM segment. The Exif APP1 and the APP13 ImageIO
  /// writes on its own are left out first, so the camera's Exif is the only one, as in a camera's
  /// file.
  public static func cameraJpeg(_ bitmap: TestBitmap, _ orientation: Int) -> [UInt8] {
    let thumbnail = encode(
      cornered(32, 24, Color.green, Color.red, cornerSize: 4), .jpeg, quality: 50)
    let xmp = segment(
      0xE1,
      Array(
        "http://ns.adobe.com/xap/1.0/\0<x:xmpmeta><rdf:Description exif:GPSLatitude=\"44,49N\"/></x:xmpmeta>"
          .utf8))
    let comment = segment(0xFE, Array(userComment.utf8))
    let jpeg = withoutSegments(encode(bitmap, .jpeg, quality: 95), [0xE1, 0xED])
    return withSegmentAfterSoi(jpeg, exifSegment(orientation, thumbnail) + xmp + comment)
  }

  /// `jpeg` with `segment`, a whole marker segment, right after SOI.
  public static func withSegmentAfterSoi(_ jpeg: [UInt8], _ segment: [UInt8]) -> [UInt8] {
    Array(jpeg[0..<2]) + segment + Array(jpeg[2...])
  }

  /// `jpeg` without the segments before its first scan whose marker is one of `markers`.
  public static func withoutSegments(_ jpeg: [UInt8], _ markers: Set<UInt8>) -> [UInt8] {
    var out = Array(jpeg[0..<2])
    var position = 2
    while position + 4 <= jpeg.count {
      let marker = jpeg[position + 1]
      if marker == 0xDA { break }
      let end = position + 2 + (Int(jpeg[position + 2]) << 8 | Int(jpeg[position + 3]))
      if !markers.contains(marker) { out += jpeg[position..<end] }
      position = end
    }
    return out + jpeg[position...]
  }

  /// A JPEG marker segment: `FF`, `marker`, the length, `payload`.
  public static func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
    let length = payload.count + 2
    return [
      0xFF, marker, UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length),
    ]
      + payload
  }

  /// An APP1 Exif segment as a camera writes one: IFD0 with `orientation`, an Exif IFD with a
  /// user comment, a GPS IFD with a latitude and a longitude, and IFD1 naming `thumbnail`, an
  /// embedded JPEG. Big-endian TIFF.
  public static func exifSegment(
    _ orientation: Int,
    _ thumbnail: [UInt8],
    userComment: String = TestImages.userComment
  ) -> [UInt8] {
    let comment = Array("ASCII\0\0\0".utf8) + Array(userComment.utf8)
    let ifd0At = 8
    let exifAt = ifd0At + ifdSize(3)
    let gpsAt = exifAt + ifdSize(1)
    let ifd1At = gpsAt + ifdSize(5)
    let commentAt = ifd1At + ifdSize(3)
    let latitudeAt = commentAt + comment.count + comment.count % 2
    let longitudeAt = latitudeAt + 24
    let thumbnailAt = longitudeAt + 24

    var tiff = TiffWriter()
    // "MM", 42, the offset of IFD0
    tiff.bytes += Array("MM".utf8)
    tiff.short(42)
    tiff.int(ifd0At)

    // IFD0: orientation, the Exif IFD, the GPS IFD; then IFD1
    tiff.short(3)
    tiff.entry(0x0112, typeShort, 1, inlineShort(orientation))
    tiff.entry(0x8769, typeLong, 1, exifAt)
    tiff.entry(0x8825, typeLong, 1, gpsAt)
    tiff.int(ifd1At)

    // Exif IFD: the user comment
    tiff.short(1)
    tiff.entry(0x9286, typeUndefined, comment.count, commentAt)
    tiff.int(0)

    // GPS IFD: version, N 44° 49', E 20° 27'
    tiff.short(5)
    tiff.entry(0x0000, typeByte, 4, 0x0203_0000)
    tiff.entry(0x0001, typeAscii, 2, Int(UInt8(ascii: "N")) << 24)
    tiff.entry(0x0002, typeRational, 3, latitudeAt)
    tiff.entry(0x0003, typeAscii, 2, Int(UInt8(ascii: "E")) << 24)
    tiff.entry(0x0004, typeRational, 3, longitudeAt)
    tiff.int(0)

    // IFD1: a JPEG thumbnail
    tiff.short(3)
    tiff.entry(0x0103, typeShort, 1, inlineShort(6))
    tiff.entry(0x0201, typeLong, 1, thumbnailAt)
    tiff.entry(0x0202, typeLong, 1, thumbnail.count)
    tiff.int(0)

    tiff.bytes += comment
    if comment.count % 2 != 0 { tiff.bytes.append(0) }
    tiff.rationals(44, 49, 0)
    tiff.rationals(20, 27, 0)
    tiff.bytes += thumbnail
    return segment(0xE1, Array("Exif\0\0".utf8) + tiff.bytes)
  }

  /// `png` with a chunk of `type` and `data` right after IHDR.
  public static func withChunkAfterIhdr(_ png: [UInt8], _ type: String, _ data: [UInt8]) -> [UInt8]
  {
    Array(png[0..<pngAfterIhdr]) + chunk(type, data) + Array(png[pngAfterIhdr...])
  }

  /// A PNG chunk with its CRC.
  public static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
    let typeBytes = Array(type.utf8)
    let crc = TestDeflate.crc32(typeBytes, data)
    return bigEndian32(data.count) + typeBytes + data + bigEndian32(Int(crc))
  }

  /// The chunk types of `png`, in order.
  public static func pngChunkTypes(_ png: [UInt8]) -> [String] {
    var types: [String] = []
    var position = pngSignatureSize
    while position + 8 <= png.count {
      let length =
        Int(png[position]) << 24 | Int(png[position + 1]) << 16 | Int(png[position + 2]) << 8
        | Int(png[position + 3])
      types.append(String(decoding: png[position + 4..<position + 8], as: UTF8.self))
      position += 12 + length
    }
    return types
  }

  /// A GIF89a of `frames` frames, each `width` × `height` of blue with a red `cornerSize` square
  /// at its top left, from a four-colour global table, with a comment extension before the first
  /// frame and, when there is more than one, the NETSCAPE loop extension. Its LZW data sends a
  /// clear code after every two pixels, so every code stays three bits wide.
  public static func gif(_ width: Int, _ height: Int, frames: Int = 1, cornerSize: Int = 4)
    -> [UInt8]
  {
    var out = Array("GIF89a".utf8)
    out += littleEndianShort(width) + littleEndianShort(height)
    // A global table of 4 colours (packed size 1), 2 bits of colour resolution; background 0
    out += [0x91, 0, 0]
    // Blue, red, black, white
    out += [0, 0, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF]
    out += [0x21, 0xFE] + subBlocks(Array(userComment.utf8))
    if frames > 1 {
      out += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0, 0, 0]
    }
    for _ in 0..<frames {
      // A graphic control extension of 0.1 s, then the image descriptor with no local table
      out += [0x21, 0xF9, 0x04, 0, 10, 0, 0, 0]
      out += [0x2C, 0, 0, 0, 0] + littleEndianShort(width) + littleEndianShort(height) + [0]
      let pixels = (0..<width * height).map { index in
        index % width < cornerSize && index / width < cornerSize ? 1 : 0
      }
      out += [UInt8(gifMinCodeSize)] + subBlocks(gifLzw(pixels))
    }
    out.append(0x3B)
    return out
  }

  /// `pixels`, indices into a four-colour table, as GIF LZW codes of three bits, least
  /// significant bit first: a clear code before every pair of pixels keeps the table from growing
  /// past seven entries, so the width never changes, then the end code.
  private static func gifLzw(_ pixels: [Int]) -> [UInt8] {
    let clear = 1 << gifMinCodeSize
    var codes: [Int] = []
    for (index, pixel) in pixels.enumerated() {
      if index % 2 == 0 { codes.append(clear) }
      codes.append(pixel)
    }
    codes.append(clear + 1)
    var packed = [UInt8](repeating: 0, count: (codes.count * 3 + 7) / 8)
    for (index, code) in codes.enumerated() {
      for bit in 0..<3 where code >> bit & 1 == 1 {
        let at = index * 3 + bit
        packed[at / 8] |= UInt8(1 << (at % 8))
      }
    }
    return packed
  }

  /// `data` as GIF sub-blocks of at most 255 bytes each, then the zero-length terminator.
  private static func subBlocks(_ data: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    var start = 0
    while start < data.count {
      let block = data[start..<min(start + 255, data.count)]
      out.append(UInt8(block.count))
      out += block
      start += block.count
    }
    out.append(0)
    return out
  }

  private static let gifMinCodeSize = 2

  private static func littleEndianShort(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }

  private static func littleEndian24(_ value: Int) -> [UInt8] {
    [
      UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
      UInt8(truncatingIfNeeded: value >> 16),
    ]
  }

  /// `webp`, a still WebP, rewritten as an extended one of `width` × `height`: a `VP8X` chunk that
  /// announces EXIF, the picture's own `VP8 ` or `VP8L` chunk, and an `EXIF` chunk holding `exif`,
  /// a TIFF structure. Anything else the encoder wrote is left out.
  public static func webpWithExif(_ webp: [UInt8], _ width: Int, _ height: Int, _ exif: [UInt8])
    -> [UInt8]
  {
    var vp8x: [UInt8] = [0x08, 0, 0, 0]
    vp8x += littleEndian24(width - 1) + littleEndian24(height - 1)
    return riffWebp(riffChunk("VP8X", vp8x) + webpImageChunk(webp) + riffChunk("EXIF", exif))
  }

  /// An animated WebP of `width` × `height`: a `VP8X` chunk with the animation flag, an `ANIM`
  /// chunk, and `frames` `ANMF` frames that each hold the picture chunk of `webp`, a still WebP of
  /// that size.
  public static func animatedWebp(_ webp: [UInt8], _ width: Int, _ height: Int, frames: Int = 2)
    -> [UInt8]
  {
    var vp8x: [UInt8] = [0x02, 0, 0, 0]
    vp8x += littleEndian24(width - 1) + littleEndian24(height - 1)
    // A white background, looping forever
    let anim: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0, 0]
    var frame = [UInt8](repeating: 0, count: 6)
    frame += littleEndian24(width - 1) + littleEndian24(height - 1)
    frame += littleEndian24(100) + [0]
    frame += webpImageChunk(webp)
    var chunks = riffChunk("VP8X", vp8x) + riffChunk("ANIM", anim)
    for _ in 0..<frames { chunks += riffChunk("ANMF", frame) }
    return riffWebp(chunks)
  }

  /// The `VP8 ` or `VP8L` chunk of `webp`, header and padding included.
  private static func webpImageChunk(_ webp: [UInt8]) -> [UInt8] {
    var position = 12
    while position + 8 <= webp.count {
      let type = String(decoding: webp[position..<position + 4], as: UTF8.self)
      let size =
        Int(webp[position + 4]) | Int(webp[position + 5]) << 8 | Int(webp[position + 6]) << 16
        | Int(webp[position + 7]) << 24
      let end = position + 8 + size + size % 2
      if type == "VP8 " || type == "VP8L" { return Array(webp[position..<end]) }
      position = end
    }
    preconditionFailure("No picture chunk")
  }

  /// A RIFF chunk: its type, its size, little-endian, `data` and a pad byte when the size is odd.
  public static func riffChunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
    Array(type.utf8) + littleEndian32(data.count) + data + (data.count % 2 == 1 ? [0] : [])
  }

  /// `chunks` in a `RIFF` … `WEBP` file.
  public static func riffWebp(_ chunks: [UInt8]) -> [UInt8] {
    Array("RIFF".utf8) + littleEndian32(4 + chunks.count) + Array("WEBP".utf8) + chunks
  }

  /// The markers of `jpeg`'s segments up to its first scan, SOI included, as `FF xx` values.
  public static func jpegMarkersBeforeScan(_ jpeg: [UInt8]) -> [UInt8] {
    var markers: [UInt8] = [0xD8]
    var position = 2
    while position + 4 <= jpeg.count {
      let marker = jpeg[position + 1]
      markers.append(marker)
      if marker == 0xDA { break }
      position += 2 + (Int(jpeg[position + 2]) << 8 | Int(jpeg[position + 3]))
    }
    return markers
  }

  /// The low 32 bits of `value`, big-endian.
  public static func bigEndian32(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
  }

  /// The low 32 bits of `value`, little-endian.
  public static func littleEndian32(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }

  private static func ifdSize(_ entries: Int) -> Int { 2 + 12 * entries + 4 }

  private static func inlineShort(_ value: Int) -> Int { value << 16 }

  private static let typeByte = 1
  private static let typeAscii = 2
  private static let typeShort = 3
  private static let typeLong = 4
  private static let typeRational = 5
  private static let typeUndefined = 7
}

/// A big-endian TIFF structure in the making: Java's `DataOutputStream` as `exifSegment` uses it.
private struct TiffWriter {
  var bytes: [UInt8] = []

  mutating func short(_ value: Int) {
    bytes += [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
  }

  mutating func int(_ value: Int) {
    bytes += TestImages.bigEndian32(value)
  }

  mutating func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) {
    short(tag)
    short(type)
    int(count)
    int(value)
  }

  mutating func rationals(_ numerators: Int...) {
    for numerator in numerators {
      int(numerator)
      int(1)
    }
  }
}

/// `java.util.Random`, as far as `TestImages.noise` draws on it: the 48-bit linear congruential
/// generator and `nextInt(0x1000000)`, which for a power of two takes the top bits of `next(31)`.
private struct JavaRandom {
  private static let multiplier: Int64 = 0x5_DEEC_E66D
  private static let mask: Int64 = (1 << 48) - 1
  private var seed: Int64

  init(seed: Int64) {
    self.seed = (seed ^ Self.multiplier) & Self.mask
  }

  private mutating func next(_ bits: Int) -> Int64 {
    seed = (seed &* Self.multiplier &+ 0xB) & Self.mask
    return seed >> (48 - Int64(bits))
  }

  /// `nextInt(0x1000000)`: `(bound * next(31)) >> 31`.
  mutating func nextInt24() -> UInt32 {
    UInt32((Int64(0x100_0000) * next(31)) >> 31)
  }
}
