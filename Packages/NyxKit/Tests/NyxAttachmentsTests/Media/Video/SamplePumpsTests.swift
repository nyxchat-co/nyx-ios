import AVFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `SamplePumps`, the pumps of a video transcode, over a fake reader output and writer input: each
/// pump runs to the end of its source and marks its sink finished once, and a failed append or a
/// stop ends every pump at once, also one whose sink is never ready again, as the inputs of a
/// writer that failed are not. An export that waited for such a pump would never end.
@Suite(.timeLimit(.minutes(1)))
struct SamplePumpsTests {
  @Test("should run every pump to the end of its source, mark each sink finished once, then end")
  func runsToTheEnd() async throws {
    // Given
    let video = FakePumpSink()
    let audio = FakePumpSink()
    let pumps = SamplePumps([
      SamplePump(source: try FakePumpSource(count: 3), sink: video, label: "test.video"),
      SamplePump(source: try FakePumpSource(count: 5), sink: audio, label: "test.audio"),
    ])
    let done = OSAllocatedUnfairLock(initialState: 0)

    // When
    pumps.run { done.withLock { $0 += 1 } }

    // Then
    #expect(await waitUntil { done.withLock { $0 } == 1 })
    #expect((video.appended, audio.appended) == (3, 5))
    #expect((video.finishes, audio.finishes) == (1, 1))
    #expect(!pumps.stopped)
  }

  @Test("should end every pump at once when an append fails, also one whose sink is never ready")
  func failedAppendEndsEveryPump() async throws {
    // Given - the video's append fails while the writer holds the audio back, and the audio input
    // of a failed writer never becomes ready again
    let video = FakePumpSink(appends: false)
    let audio = FakePumpSink(ready: false)
    let pumps = SamplePumps([
      SamplePump(source: try FakePumpSource(count: 3), sink: video, label: "test.video"),
      SamplePump(source: try FakePumpSource(count: 3), sink: audio, label: "test.audio"),
    ])
    let done = OSAllocatedUnfairLock(initialState: 0)

    // When
    pumps.run { done.withLock { $0 += 1 } }

    // Then - done, the audio's pump ended without its sink ever calling it
    #expect(await waitUntil { done.withLock { $0 } == 1 })
    #expect(video.appended == 1)
    #expect(audio.appended == 0)
    #expect((video.finishes, audio.finishes) == (1, 1))
    #expect(pumps.stopped)
  }

  @Test("should end a pump that waits for its sink once stopped, and only once")
  func stopEndsAWaitingPump() async throws {
    // Given - a sink that is never ready
    let sink = FakePumpSink(ready: false)
    let pumps = SamplePumps([
      SamplePump(source: try FakePumpSource(count: 3), sink: sink, label: "test.video")
    ])
    let done = OSAllocatedUnfairLock(initialState: 0)
    pumps.run { done.withLock { $0 += 1 } }

    // When
    pumps.stop()
    pumps.stop()

    // Then
    #expect(await waitUntil { done.withLock { $0 } == 1 })
    #expect(sink.finishes == 1)
    #expect(pumps.stopped)
    // ...and nothing more comes
    try await Task.sleep(for: .milliseconds(50))
    #expect(done.withLock { $0 } == 1)
    #expect(sink.finishes == 1)
  }

  @Test("should leave the sink of a pump ended before it ran alone, and finish it once it runs")
  func endBeforeRun() async throws {
    // Given - ended before it runs, as one pump's failed append can end the next before the
    // export has run it
    let sink = FakePumpSink()
    let pump = SamplePump(source: try FakePumpSource(count: 3), sink: sink, label: "test.video")
    pump.end()
    try await Task.sleep(for: .milliseconds(50))

    // Then - the sink is left alone, as a writer that did not start writing raises on an input
    // marked finished
    #expect(sink.finishes == 0)

    // When
    let done = OSAllocatedUnfairLock(initialState: 0)
    pump.run(stopped: { false }, onFailedAppend: {}, done: { done.withLock { $0 += 1 } })

    // Then - it finishes at once, pumping nothing
    #expect(await waitUntil { done.withLock { $0 } == 1 })
    #expect(sink.finishes == 1)
    #expect(sink.appended == 0)
  }
}

/// A reader output with `count` samples, empty ones.
final class FakePumpSource: PumpSource, @unchecked Sendable {
  private let sample: CMSampleBuffer
  private let left: OSAllocatedUnfairLock<Int>

  init(count: Int) throws {
    sample = try CMSampleBuffer(
      dataBuffer: nil, formatDescription: nil, numSamples: 0, sampleTimings: [], sampleSizes: [])
    left = OSAllocatedUnfairLock(initialState: count)
  }

  func copyNextSampleBuffer() -> CMSampleBuffer? {
    let taken = left.withLock {
      guard $0 > 0 else { return false }
      $0 -= 1
      return true
    }
    return taken ? sample : nil
  }
}

/// A writer input that is always ready or never, and whose appends succeed or fail: a ready one
/// calls its block once it is asked to, a sink that is never ready never calls it.
final class FakePumpSink: PumpSink, @unchecked Sendable {
  private let ready: Bool
  private let appends: Bool
  private let state = OSAllocatedUnfairLock(initialState: (appended: 0, finishes: 0))

  init(ready: Bool = true, appends: Bool = true) {
    self.ready = ready
    self.appends = appends
  }

  var appended: Int { state.withLock { $0.appended } }

  var finishes: Int { state.withLock { $0.finishes } }

  var isReadyForMoreMediaData: Bool { ready && state.withLock { $0.finishes == 0 } }

  func requestMediaDataWhenReady(
    on queue: DispatchQueue, using block: @escaping @Sendable () -> Void
  ) {
    if ready { queue.async(execute: block) }
  }

  func append(_ sample: CMSampleBuffer) -> Bool {
    state.withLock { $0.appended += 1 }
    return appends
  }

  func markAsFinished() {
    state.withLock { $0.finishes += 1 }
  }
}
