import Testing

@testable import NyxAttachments

/// `AnimatedImageSanitizer` (`attachments.md`, "Animated images"): what each format keeps and
/// drops. nyx-android's `AnimatedImageSanitizerTest`, case for case.
@Suite(.timeLimit(.minutes(1)))
struct AnimatedImageSanitizerTests {
  private static func ascii(_ text: String) -> [UInt8] { Array(text.utf8) }

  private static func le32(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }

  private static func be32(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * (3 - $0))) }
  }

  // MARK: - GIF

  private static let gifHeader =
    ascii("GIF89a") + [4, 0, 3, 0, 0x81, 0, 0] + [UInt8](repeating: 7, count: 12)
  private static let gce: [UInt8] = [0x21, 0xF9, 4, 0, 10, 0, 0, 0]
  private static let frame: [UInt8] = [0x2C, 0, 0, 0, 0, 4, 0, 3, 0, 0, 2, 3, 1, 2, 3, 0]
  private static let loop: [UInt8] = [0x21, 0xFF, 11] + ascii("NETSCAPE2.0") + [3, 1, 0, 0, 0]
  private static let comment: [UInt8] = [0x21, 0xFE, 5] + ascii("hello") + [0]
  private static let xmp: [UInt8] =
    [0x21, 0xFF, 11] + ascii("XMP DataXMP") + [4] + ascii("<x/>") + [0]
  private static let plainText: [UInt8] =
    [0x21, 0x01, 12] + [UInt8](repeating: 0, count: 12) + [2] + ascii("hi") + [0]
  private static let trailer: [UInt8] = [0x3B]

  private static func gif(_ blocks: [UInt8]...) -> [UInt8] {
    gifHeader + Array(blocks.joined()) + trailer
  }

  @Test("should rewrite a GIF to the parts a decoder needs")
  func rewritesAGif() {
    let clean = Self.gif(Self.loop, Self.gce, Self.frame, Self.gce, Self.frame)
    let table: [(name: String, input: [UInt8])] = [
      (
        "comment, XMP and plain text dropped",
        Self.gif(
          Self.comment, Self.xmp, Self.loop, Self.plainText, Self.gce, Self.frame, Self.comment,
          Self.gce, Self.frame, Self.xmp)
      ),
      ("already clean", clean),
      ("data after the trailer ignored", clean + Self.ascii("trailing")),
    ]
    for row in table {
      let out = AnimatedImageSanitizer.sanitize(row.input)
      #expect(out?.bytes == clean, "\(row.name)")
      #expect(out?.mediaType == "image/gif", "\(row.name)")
      #expect(out?.width == 4 && out?.height == 3, "\(row.name)")
    }
  }

  @Test("should write the graphic control with its reserved bits cleared")
  func clearsGraphicControlBits() {
    let loud: [UInt8] = [0x21, 0xF9, 4, 0xFF, 10, 0, 7, 0]
    let out = AnimatedImageSanitizer.sanitize(Self.gif(loud, Self.frame))
    #expect(out?.bytes == Self.gif([0x21, 0xF9, 4, 0x1F, 10, 0, 7, 0], Self.frame))
  }

  @Test("should drop a loop extension that is not one three-byte sub-block")
  func dropsASplitLoopExtension() {
    let split: [UInt8] = [0x21, 0xFF, 11] + Self.ascii("NETSCAPE2.0") + [1, 1, 2, 0, 0, 0]
    let out = AnimatedImageSanitizer.sanitize(
      Self.gifHeader + split + Self.gce + Self.frame + Self.trailer)
    #expect(out?.bytes == Self.gif(Self.gce, Self.frame))
  }

  @Test("should refuse a GIF that breaks off, has no frame or names too large a canvas")
  func refusesABrokenGif() {
    var tooWide = Self.gifHeader
    tooWide[6] = 0
    tooWide[7] = 0x50
    let table: [(name: String, input: [UInt8])] = [
      ("no trailer", Self.gifHeader + Self.gce + Self.frame),
      ("cut inside a frame", Self.gifHeader + Self.gce + Array(Self.frame.dropLast(4))),
      ("no frame", Self.gifHeader + Self.trailer),
      ("unknown block", Self.gifHeader + [0x55] + Self.trailer),
      ("canvas over 16 384 px", tooWide + Self.gce + Self.frame + Self.trailer),
      (
        "frame wider than the screen",
        Self.gifHeader + Self.gce + Self.frame.with(5, at: 5) + Self.trailer
      ),
      (
        "frame past the bottom of the screen",
        Self.gifHeader + Self.gce + Self.frame.with(1, at: 3) + Self.trailer
      ),
      (
        "graphic control of another size",
        Self.gifHeader + [0x21, 0xF9, 5, 0, 10, 0, 0, 0, 0] + Self.frame + Self.trailer
      ),
    ]
    for row in table {
      #expect(AnimatedImageSanitizer.sanitize(row.input) == nil, "\(row.name)")
    }
  }

  // MARK: - WebP

  private static func riff(_ type: String, _ payload: [UInt8]) -> [UInt8] {
    ascii(type) + le32(payload.count) + payload + (payload.count % 2 == 1 ? [0] : [])
  }

  private static func webp(_ chunks: [UInt8]...) -> [UInt8] {
    let body = Array(chunks.joined())
    return ascii("RIFF") + le32(4 + body.count) + ascii("WEBP") + body
  }

  private static func vp8x(_ flags: UInt8) -> [UInt8] {
    riff("VP8X", [flags, 0, 0, 0, 9, 0, 0, 4, 0, 0])
  }

  private static let anim = riff("ANIM", [255, 255, 255, 255, 0, 0])
  private static let picture = riff("VP8L", [0x2F, 9, 0, 0, 0, 1, 2, 3])
  private static let alpha = riff("ALPH", [0, 1, 2])
  private static let anmfHeader = [UInt8](repeating: 0, count: 16)
  private static let exif = riff("EXIF", ascii("Exif") + [0, 0] + ascii("GPS"))
  private static let xmpChunk = riff("XMP ", ascii("<x:xmpmeta/>"))
  private static let icc = riff("ICCP", [UInt8](repeating: 1, count: 20))

  @Test("should rewrite a WebP to the parts a decoder needs and clear the metadata flags")
  func rewritesAWebp() {
    let clean = Self.webp(
      Self.vp8x(0x12), Self.anim,
      Self.riff("ANMF", Self.anmfHeader + Self.alpha + Self.picture),
      Self.riff("ANMF", Self.anmfHeader + Self.picture))
    let dirty = Self.webp(
      Self.vp8x(0x3E), Self.icc, Self.anim,
      Self.riff(
        "ANMF",
        Self.anmfHeader + Self.riff("XXXX", [UInt8](repeating: 0, count: 5)) + Self.alpha
          + Self.picture),
      Self.exif,
      Self.riff(
        "ANMF",
        Self.anmfHeader + Self.picture + Self.riff("EXIF", [UInt8](repeating: 0, count: 3))),
      Self.xmpChunk)
    for (name, input) in [("metadata chunks and flags", dirty), ("already clean", clean)] {
      let out = AnimatedImageSanitizer.sanitize(input)
      #expect(out?.bytes == clean, "\(name)")
      #expect(out?.mediaType == "image/webp", "\(name)")
      #expect(out?.width == 10 && out?.height == 5, "\(name)")
    }
  }

  @Test("should refuse a WebP frame outside the canvas or with more than one bitstream")
  func refusesABadWebpFrame() {
    func frame(_ x: UInt8, _ width: UInt8, _ parts: [UInt8]...) -> [UInt8] {
      let header: [UInt8] = [x, 0, 0, 0, 0, 0, width - 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
      return Self.webp(
        Self.vp8x(0x02), Self.anim, Self.riff("ANMF", header + Array(parts.joined())))
    }
    let table: [(name: String, input: [UInt8])] = [
      ("frame past the right edge", frame(5, 6, Self.picture)),
      ("two bitstreams in a frame", frame(0, 1, Self.picture, Self.picture)),
      ("no bitstream in a frame", frame(0, 1, Self.alpha)),
      (
        "frame before VP8X",
        Self.webp(Self.anim, Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
      (
        "VP8X after another chunk",
        Self.webp(
          Self.alpha, Self.vp8x(0x02), Self.anim,
          Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
      (
        "second VP8X",
        Self.webp(
          Self.vp8x(0x02), Self.vp8x(0x02), Self.anim,
          Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
      (
        "VP8X of 12 bytes",
        Self.webp(
          Self.riff("VP8X", [2, 0, 0, 0, 9, 0, 0, 4, 0, 0, 0, 0]), Self.anim,
          Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
      ("ANIM without VP8X", Self.webp(Self.anim, Self.picture)),
      (
        "second ANIM",
        Self.webp(
          Self.vp8x(0x02), Self.anim, Self.anim,
          Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
      (
        "ANIM of 8 bytes",
        Self.webp(
          Self.vp8x(0x02), Self.riff("ANIM", Self.zeros(8)),
          Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
      (
        "a still beside an animated frame",
        Self.webp(
          Self.vp8x(0x02), Self.anim, Self.picture,
          Self.riff("ANMF", Self.anmfHeader + Self.picture))
      ),
    ]
    for row in table {
      #expect(AnimatedImageSanitizer.sanitize(row.input) == nil, "\(row.name)")
    }
    #expect(AnimatedImageSanitizer.sanitize(frame(2, 6, Self.picture))?.width == 10)
  }

  @Test("should clear the reserved bits of an animation frame header")
  func clearsFrameHeaderBits() {
    var loud = Self.anmfHeader
    loud[15] = 0xFF
    var clean = Self.anmfHeader
    clean[15] = 3
    let out = AnimatedImageSanitizer.sanitize(
      Self.webp(Self.vp8x(0x02), Self.anim, Self.riff("ANMF", loud + Self.picture)))
    #expect(
      out?.bytes == Self.webp(Self.vp8x(0x02), Self.anim, Self.riff("ANMF", clean + Self.picture)))
  }

  @Test("should size a WebP with no VP8X from its picture and refuse one that breaks off")
  func sizesAPlainWebp() {
    let still = AnimatedImageSanitizer.sanitize(Self.webp(Self.picture, Self.exif))
    #expect(still?.bytes == Self.webp(Self.picture))
    #expect(still?.width == 10 && still?.height == 1)

    let whole = Self.webp(
      Self.vp8x(0x02), Self.anim, Self.riff("ANMF", Self.anmfHeader + Self.picture))
    let table: [(name: String, input: [UInt8])] = [
      ("cut inside a chunk", Array(whole.dropLast(6))),
      ("no picture", Self.webp(Self.vp8x(0x02), Self.anim)),
      ("short VP8X", Self.webp(Self.riff("VP8X", [2, 0, 0]), Self.picture)),
    ]
    for row in table {
      #expect(AnimatedImageSanitizer.sanitize(row.input) == nil, "\(row.name)")
    }
  }

  // MARK: - APNG

  private static func png(_ type: String, _ payload: [UInt8] = []) -> [UInt8] {
    be32(payload.count) + ascii(type) + payload + [1, 2, 3, 4]
  }

  private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let ihdr = png("IHDR", be32(6) + be32(8) + [8, 6, 0, 0, 0])
  private static let actl = png("acTL", [UInt8](repeating: 1, count: 8))
  private static func fctl(
    width: Int = 6, height: Int = 8, left: Int = 0, top: Int = 0
  ) -> [UInt8] {
    png("fcTL", be32(0) + be32(width) + be32(height) + be32(left) + be32(top) + zeros(6))
  }
  private static let fctl = fctl()
  private static let idat = png("IDAT", [UInt8](repeating: 3, count: 9))
  private static let fdat = png("fdAT", [UInt8](repeating: 4, count: 12))
  private static let iend = png("IEND")

  private static func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

  @Test("should rewrite an APNG to the chunks a decoder needs")
  func rewritesAnApng() {
    let clean = Array(
      [
        Self.signature, Self.ihdr, Self.actl, Self.png("PLTE", Self.zeros(6)),
        Self.png("tRNS", Self.zeros(2)), Self.fctl, Self.idat, Self.fctl, Self.fdat, Self.iend,
      ].joined())
    let dirty = Array(
      [
        Self.signature, Self.ihdr, Self.png("tEXt", Self.ascii("Author") + [0] + Self.ascii("me")),
        Self.actl, Self.png("iCCP", Self.zeros(8)), Self.png("tIME", Self.zeros(7)),
        Self.png("PLTE", Self.zeros(6)), Self.png("tRNS", Self.zeros(2)),
        Self.png("zTXt", Self.zeros(5)), Self.fctl, Self.idat, Self.png("eXIf", Self.zeros(6)),
        Self.fctl, Self.fdat, Self.png("iTXt", Self.zeros(9)), Self.png("gAMA", Self.zeros(4)),
        Self.png("prVt", Self.zeros(2)), Self.iend,
      ].joined())
    for (name, input) in [("metadata chunks", dirty), ("already clean", clean)] {
      let out = AnimatedImageSanitizer.sanitize(input)
      #expect(out?.bytes == clean, "\(name)")
      #expect(out?.mediaType == "image/apng", "\(name)")
      #expect(out?.width == 6 && out?.height == 8, "\(name)")
    }
  }

  @Test("should refuse an APNG that breaks off, lacks its data or starts with another chunk")
  func refusesABrokenApng() {
    let table: [(name: String, input: [UInt8])] = [
      ("no IEND", Array([Self.signature, Self.ihdr, Self.actl, Self.fctl, Self.idat].joined())),
      (
        "cut inside a chunk",
        Array([Self.signature, Self.ihdr, Self.actl, Array(Self.idat.dropLast(5))].joined())
      ),
      ("no IDAT", Array([Self.signature, Self.ihdr, Self.actl, Self.iend].joined())),
      (
        "frame past the right edge",
        Array(
          [Self.signature, Self.ihdr, Self.actl, Self.fctl(left: 1), Self.idat, Self.iend].joined())
      ),
      (
        "frame taller than the image",
        Array(
          [Self.signature, Self.ihdr, Self.actl, Self.fctl(height: 9), Self.idat, Self.iend]
            .joined())
      ),
      (
        "fcTL of another size",
        Array(
          [
            Self.signature, Self.ihdr, Self.actl, Self.png("fcTL", Self.zeros(25)), Self.idat,
            Self.iend,
          ].joined())
      ),
      (
        "second IHDR of another size",
        Array(
          [
            Self.signature, Self.ihdr, Self.png("IHDR", Self.zeros(2)), Self.actl, Self.fctl,
            Self.idat, Self.iend,
          ].joined())
      ),
      (
        "second IHDR",
        Array(
          [Self.signature, Self.ihdr, Self.ihdr, Self.actl, Self.fctl, Self.idat, Self.iend]
            .joined())
      ),
      (
        "no acTL, a still PNG",
        Array([Self.signature, Self.ihdr, Self.idat, Self.iend].joined())
      ),
      (
        "acTL after IDAT",
        Array([Self.signature, Self.ihdr, Self.idat, Self.actl, Self.iend].joined())
      ),
      (
        "second acTL",
        Array(
          [Self.signature, Self.ihdr, Self.actl, Self.actl, Self.fctl, Self.idat, Self.iend]
            .joined())
      ),
      (
        "IEND with data",
        Array(
          [
            Self.signature, Self.ihdr, Self.actl, Self.fctl, Self.idat,
            Self.png("IEND", Self.zeros(2)),
          ].joined())
      ),
      (
        "no IHDR first",
        Array([Self.signature, Self.actl, Self.ihdr, Self.idat, Self.iend].joined())
      ),
    ]
    for row in table {
      #expect(AnimatedImageSanitizer.sanitize(row.input) == nil, "\(row.name)")
    }
  }

  @Test("should refuse bytes of one format claimed as another")
  func refusesAWrongClaim() {
    let bytes = Self.gif(Self.gce, Self.frame)
    for (claimed, accepted) in [("image/gif", true), ("image/webp", false), ("image/apng", false)] {
      #expect(
        (AnimatedImageSanitizer.sanitize(bytes, claimedMediaType: claimed) != nil) == accepted,
        "\(claimed)")
    }
  }

  @Test("should refuse bytes that are none of the three formats")
  func refusesOtherBytes() {
    let table: [(name: String, input: [UInt8])] = [
      ("text", Self.ascii("not an image at all, only text")),
      ("empty", []),
      ("JPEG", [0xFF, 0xD8, 0xFF, 0xE0] + Self.zeros(40)),
    ]
    for row in table {
      #expect(AnimatedImageSanitizer.sanitize(row.input) == nil, "\(row.name)")
    }
  }
}

extension Array where Element == UInt8 {
  fileprivate func with(_ value: UInt8, at index: Int) -> [UInt8] {
    var copy = self
    copy[index] = value
    return copy
  }
}
