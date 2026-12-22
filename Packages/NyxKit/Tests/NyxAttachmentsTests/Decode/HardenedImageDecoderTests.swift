import CoreGraphics
import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `HardenedImageDecoder` (`docs/protocols/attachments.md`, "On the device"): the port of
/// nyx-android's `IsolatedImageDecoderTest`, its cases renamed where a word of the binding has an
/// iOS counterpart (docs/parity.md), against a stand-in for the decode where Android has one for
/// the service: one decode at a time, each on a worker of its own, when it gives up (5 s, a caller
/// that stops waiting), and that the next decode then runs at once instead of behind the one left
/// running, while no more than `HardenedImageDecoder.maxWorkers` workers are ever alive. One test
/// runs the real engine behind it, so a JPEG goes all the way through.
///
/// Time is a `TestClock`: a stand-in that answers at once never needs it, and one that blocks, as
/// a hung decoder does, blocks its worker thread until the test ends. The cases of Android's
/// binding (a dead process, a cut pipe, a reply header, an unbindable service, the idle unbind)
/// have no counterpart in one process (docs/parity.md, Attachments).
@Suite("HardenedImageDecoder", .timeLimit(.minutes(1)))
final class HardenedImageDecoderTests: Sendable {
  /// The decodes the stand-in was asked for, with the bytes each read, how many workers ran, and
  /// the most that ran at once.
  private final class Calls: Sendable {
    private let state = OSAllocatedUnfairLock(
      initialState: (
        requests: [DecodeRequest](), inputs: [[UInt8]](), workers: 0, running: 0, mostAtOnce: 0
      ))

    var requests: [DecodeRequest] { state.withLock { $0.requests } }
    var inputs: [[UInt8]] { state.withLock { $0.inputs } }
    var workers: Int { state.withLock { $0.workers } }
    var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }

    func record(_ request: DecodeRequest, _ source: ImageSource) throws {
      let input = try readAll(source.open())
      state.withLock {
        $0.requests.append(request)
        $0.inputs.append(input)
      }
    }

    func started() {
      state.withLock {
        $0.workers += 1
        $0.running += 1
        $0.mostAtOnce = max($0.mostAtOnce, $0.running)
      }
    }

    func ended() { state.withLock { $0.running -= 1 } }
  }

  private let jpeg = TestImages.encode(
    TestBitmap(width: 64, height: 48, color: TestImages.Color.red), .jpeg)
  private let png = TestImages.encode(
    TestBitmap(width: 8, height: 8, color: TestImages.Color.green), .png)
  private let calls = Calls()
  private let clock = TestClock()
  /// What blocks a hung stand-in's worker; let go of at the end of each test.
  private let hung = DispatchSemaphore(value: 0)

  deinit {
    for _ in 0..<4 { hung.signal() }
  }

  private func decoder(
    _ decode: @escaping @Sendable (DecodeRequest, ImageSource) throws -> DecodeResult
  ) -> HardenedImageDecoder {
    let calls = calls
    return HardenedImageDecoder(
      decode: { request, source in
        calls.started()
        defer { calls.ended() }
        return try decode(request, source)
      },
      clock: clock)
  }

  /// A stand-in that reads the bytes, then never answers until the test ends.
  private var hangs: @Sendable (DecodeRequest, ImageSource) throws -> DecodeResult {
    let calls = calls
    let hung = hung
    return { request, source in
      try calls.record(request, source)
      hung.wait()
      return .failed(.undecodable)
    }
  }

  private func source(_ bytes: [UInt8]) throws -> ImageSource {
    try #require(ImageSource.of(Data(bytes)))
  }

  // MARK: - A decode

  @Test("a JPEG goes through the decode and comes back as an image of the target size")
  func decodesJpeg() async throws {
    let calls = calls
    let decoder = decoder { request, source in
      try calls.record(request, source)
      return try ImageDecodeEngine().decode(request, source)
    }

    let result = try await decoder.decode(
      source(jpeg), kind: .image, targetWidth: 32, targetHeight: 32)

    guard case .decoded(let image) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(image.width == 32)
    #expect(image.height == 24)
    #expect(image.bitsPerComponent == 8)
    #expect(image.bitsPerPixel == 32)
    #expect(image.colorSpace?.name == CGColorSpace.sRGB)
    let pixel = TestBitmap(image).pixel(16, 12)
    #expect(TestImages.Color.redChannel(pixel) > 220)
    #expect(TestImages.Color.greenChannel(pixel) < 40)
    #expect(
      calls.requests == [
        DecodeRequest(kind: .image, format: .jpeg, targetWidth: 32, targetHeight: 32)
      ])
    #expect(calls.inputs == [jpeg])
  }

  @Test("the pixels of a decode land in the image as they were encoded")
  func pixelsAsEncoded() async throws {
    var bitmap = TestBitmap(width: 2, height: 1)
    bitmap.setPixel(0, 0, TestImages.Color.red)
    bitmap.setPixel(1, 0, TestImages.Color.blue)
    let decoder = decoder { try ImageDecodeEngine().decode($0, $1) }

    let result = try await decoder.decode(
      source(TestImages.encode(bitmap, .png)), kind: .image, targetWidth: 2, targetHeight: 2)

    guard case .decoded(let image) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(TestBitmap(image).pixel(0, 0) == TestImages.Color.red)
    #expect(TestBitmap(image).pixel(1, 0) == TestImages.Color.blue)
  }

  // MARK: - The size check

  @Test("an image decoded larger than the request is undecodable")
  func largerThanRequest() async throws {
    let engine = ImageDecodeEngine { _, _ in
      TestBitmap(width: 641, height: 480, color: TestImages.Color.red).cgImage()
    }
    let decoder = decoder { try engine.decode($0, $1) }

    let result = try await decoder.decode(
      source(jpeg), kind: .image, targetWidth: 640, targetHeight: 480)

    #expect(result == .failed(.undecodable))
  }

  @Test("a refusal comes back as its failure and the next decode runs as the first did")
  func refusalThenNext() async throws {
    let calls = calls
    let decoder = decoder { request, source in
      try calls.record(request, source)
      return .failed(.refusedDimensions)
    }

    let first = try await decoder.decode(
      source(jpeg), kind: .image, targetWidth: 640, targetHeight: 480)
    let second = try await decoder.decode(
      source(jpeg), kind: .thumbnail, targetWidth: 128, targetHeight: 128)

    #expect(first == .failed(.refusedDimensions))
    #expect(second == .failed(.refusedDimensions))
    #expect(calls.requests.count == 2)
    #expect(calls.workers == 2)
  }

  // MARK: - Giving up

  @Test("no image within 5 s is a timeout, the decode left running on its worker")
  func timeout() async throws {
    let decoder = decoder(hangs)
    let pending = Task {
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 640, targetHeight: 480)
    }
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(5))
    let result = try await pending.value

    #expect(result == .failed(.timeout))
    #expect(clock.now == .at(.seconds(5)))
    #expect(await waitUntil { self.calls.requests.count == 1 })
  }

  @Test("a decode just short of 5 s is no timeout")
  func notYetTimeout() async throws {
    let gate = DispatchSemaphore(value: 0)
    let decoder = decoder { request, source in
      gate.wait()
      return try ImageDecodeEngine().decode(request, source)
    }
    let pending = Task {
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 64, targetHeight: 64)
    }
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .milliseconds(4_999))
    gate.signal()
    let result = try await pending.value

    guard case .decoded = result else {
      Issue.record("\(result)")
      return
    }
  }

  @Test("the next decode after a timeout runs at once on a worker of its own")
  func nextAfterTimeout() async throws {
    let calls = calls
    let hangs = hangs
    let decoder = decoder { request, source in
      if calls.requests.isEmpty { return try hangs(request, source) }
      try calls.record(request, source)
      return .failed(.refusedDimensions)
    }
    let first = Task {
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 640, targetHeight: 480)
    }
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(5))
    #expect(try await first.value == .failed(.timeout))

    let second = try await decoder.decode(
      source(jpeg), kind: .image, targetWidth: 640, targetHeight: 480)

    #expect(second == .failed(.refusedDimensions))
    #expect(calls.workers == 2)
    #expect(calls.requests.count == 2)
  }

  @Test("a caller that stops waiting gets a cancellation at once, its decode left on its worker")
  func callerCancels() async throws {
    let decoder = decoder(hangs)
    let caller = Task {
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 640, targetHeight: 480)
    }
    #expect(await waitUntil { self.calls.requests.count == 1 })
    clock.advance(by: .seconds(1))

    caller.cancel()

    await #expect(throws: CancellationError.self) { try await caller.value }
    #expect(clock.now == .at(.seconds(1)))
    #expect(await waitUntil { self.clock.sleeperCount == 0 })
  }

  @Test(
    "the decode after a cancelled one runs at once instead of waiting behind the one still decoding"
  )
  func nextAfterCancel() async throws {
    // The PNG keeps its worker busy until the test ends; the JPEG is answered at once
    let calls = calls
    let hangs = hangs
    let decoder = decoder { request, source in
      if request.format == .png { return try hangs(request, source) }
      try calls.record(request, source)
      return .decoded(TestBitmap(width: 2, height: 1).cgImage())
    }
    let png = try source(self.png)
    let caller = Task {
      try await decoder.decode(png, kind: .image, targetWidth: 640, targetHeight: 480)
    }
    #expect(await waitUntil { self.calls.requests.count == 1 })
    caller.cancel()
    _ = try? await caller.value

    let result = try await decoder.decode(
      source(jpeg), kind: .image, targetWidth: 2, targetHeight: 2)

    guard case .decoded = result else {
      Issue.record("\(result)")
      return
    }
    #expect(calls.workers == 2)
    #expect(
      calls.requests.last
        == DecodeRequest(kind: .image, format: .jpeg, targetWidth: 2, targetHeight: 2))
  }

  @Test("a decode that finds two left behind still running starts once one of them ends")
  func waitsForLeftBehind() async throws {
    let decoder = pngsHang()
    try await leaveTwoBehind(decoder)
    let third = Task {
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 2, targetHeight: 2)
    }
    #expect(await clock.waitForSleepers(1))
    #expect(calls.workers == 2)

    hung.signal()
    let result = try await third.value

    guard case .decoded = result else {
      Issue.record("\(result)")
      return
    }
    #expect(calls.workers == 3)
    #expect(calls.mostAtOnce == HardenedImageDecoder.maxWorkers)
  }

  @Test(
    "a decode that finds two left behind still running for 5 s is a timeout, its decode never started"
  )
  func timeoutBehindLeftBehind() async throws {
    let decoder = pngsHang()
    try await leaveTwoBehind(decoder)
    let third = Task {
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 2, targetHeight: 2)
    }
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(5))
    let result = try await third.value
    hung.signal()
    let fourth = try await decoder.decode(
      source(jpeg), kind: .image, targetWidth: 2, targetHeight: 2)

    #expect(result == .failed(.timeout))
    guard case .decoded = fourth else {
      Issue.record("\(fourth)")
      return
    }
    #expect(calls.workers == 3)
    #expect(calls.requests.filter { $0.format == .jpeg }.count == 1)
    #expect(calls.mostAtOnce == HardenedImageDecoder.maxWorkers)
  }

  /// A decoder whose stand-in keeps a PNG's worker busy until the test lets it go, and answers a
  /// JPEG at once.
  private func pngsHang() -> HardenedImageDecoder {
    let calls = calls
    let hangs = hangs
    return decoder { request, source in
      if request.format == .png { return try hangs(request, source) }
      try calls.record(request, source)
      return .decoded(TestBitmap(width: 2, height: 1).cgImage())
    }
  }

  /// Two PNG decodes of `decoder` whose callers stopped waiting, their workers left running.
  private func leaveTwoBehind(_ decoder: HardenedImageDecoder) async throws {
    let png = try source(self.png)
    for count in 1...2 {
      let caller = Task {
        try await decoder.decode(png, kind: .image, targetWidth: 640, targetHeight: 480)
      }
      #expect(await waitUntil { self.calls.requests.count == count })
      caller.cancel()
      await #expect(throws: CancellationError.self) { try await caller.value }
    }
  }

  @Test("an error reading the source reaches the caller")
  func sourceError() async throws {
    let decoder = decoder { try ImageDecodeEngine().decode($0, $1) }
    let failing = ImageSource.sniffed(.jpeg) { throw TestFailure("unreadable") }

    await #expect(throws: TestFailure("unreadable")) {
      try await decoder.decode(failing, kind: .image, targetWidth: 64, targetHeight: 64)
    }
  }

  // MARK: - What never reaches the decode

  @Test(
    "bytes that are neither JPEG nor PNG, a PNG thumbnail and a target out of range never reach the decode"
  )
  func neverReached() async throws {
    let decoder = decoder { try ImageDecodeEngine().decode($0, $1) }

    #expect(ImageSource.of(Data(Array("GIF89a".utf8) + [UInt8](repeating: 0, count: 16))) == nil)
    #expect(
      ImageSource.of(
        Data(
          Array("RIFF".utf8) + [UInt8](repeating: 0, count: 4) + Array("WEBP".utf8)
            + [UInt8](repeating: 0, count: 16))) == nil)
    #expect(ImageSource.of(Data()) == nil)
    #expect(
      try await decoder.decode(source(png), kind: .thumbnail, targetWidth: 64, targetHeight: 64)
        == .failed(.refusedFormat))
    #expect(
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 0, targetHeight: 64)
        == .failed(.badRequest))
    #expect(
      try await decoder.decode(source(jpeg), kind: .image, targetWidth: 16_385, targetHeight: 64)
        == .failed(.badRequest))
    #expect(calls.workers == 0)
  }
}
