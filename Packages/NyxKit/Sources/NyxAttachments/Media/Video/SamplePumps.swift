import AVFoundation
import os

/// What a `SamplePump` reads samples from: an `AVAssetReaderOutput` outside tests.
protocol PumpSource: AnyObject {
  /// The next sample, or nil once there is none.
  func copyNextSampleBuffer() -> CMSampleBuffer?
}

/// What a `SamplePump` appends samples to: an `AVAssetWriterInput` outside tests.
protocol PumpSink: AnyObject {
  /// Whether it takes a sample now.
  var isReadyForMoreMediaData: Bool { get }

  /// Calls `block` on `queue` whenever it becomes ready, until it is marked finished.
  func requestMediaDataWhenReady(
    on queue: DispatchQueue, using block: @escaping @Sendable () -> Void)

  /// Appends `sample`; false once its writer cannot take it.
  func append(_ sample: CMSampleBuffer) -> Bool

  /// Takes no more samples, and calls no block again once this ran on the block's queue.
  func markAsFinished()
}

extension AVAssetReaderOutput: PumpSource {}

extension AVAssetWriterInput: PumpSink {}

/// Copies the samples of one source into one sink, on a serial queue of its own.
///
/// `@unchecked Sendable`: the source, the sink, `finished`, `ending` and `done` are touched on
/// `queue` only.
final class SamplePump: @unchecked Sendable {
  private let source: any PumpSource
  private let sink: any PumpSink
  private let queue: DispatchQueue
  private var finished = false
  private var ending = false
  private var done: (@Sendable () -> Void)?

  init(source: any PumpSource, sink: any PumpSink, label: String) {
    self.source = source
    self.sink = sink
    queue = DispatchQueue(label: label)
  }

  /// Pumps until the source runs dry, an append fails, `stopped` says so or `end()` is called,
  /// then marks the sink finished and calls `done`, once. A pump that `end()` reached before it
  /// ran finishes at once.
  func run(
    stopped: @escaping @Sendable () -> Bool, onFailedAppend: @escaping @Sendable () -> Void,
    done: @escaping @Sendable () -> Void
  ) {
    queue.async { [self] in
      self.done = done
      if ending {
        finish()
        return
      }
      sink.requestMediaDataWhenReady(on: queue) { [self] in
        while !finished && sink.isReadyForMoreMediaData {
          guard !stopped(), let sample = source.copyNextSampleBuffer() else {
            finish()
            return
          }
          if !sink.append(sample) {
            onFailedAppend()
            finish()
            return
          }
        }
      }
    }
  }

  /// Marks the sink finished and calls `done` now, on the pump's queue, rather than at the sink's
  /// next call, which a sink whose writer failed never makes. Nothing for a pump that has
  /// finished; a pump that has not run yet finishes once it runs, and leaves its sink alone until
  /// then.
  func end() {
    queue.async { [self] in
      ending = true
      finish()
    }
  }

  private func finish() {
    guard !finished, let done else { return }
    finished = true
    sink.markAsFinished()
    done()
  }
}

/// The pumps of one export, run together: `whenDone` runs once every one of them has finished.
/// A failed append, or `stop()`, ends every pump at once.
final class SamplePumps: Sendable {
  private let pumps: [SamplePump]
  private let stopRequested = OSAllocatedUnfairLock(initialState: false)

  init(_ pumps: [SamplePump]) {
    self.pumps = pumps
  }

  /// Whether `stop()` was called or an append failed.
  var stopped: Bool { stopRequested.withLock { $0 } }

  /// Runs every pump, then `whenDone`, once, on a queue of its own.
  func run(whenDone: @escaping @Sendable () -> Void) {
    let group = DispatchGroup()
    let stopRequested = stopRequested
    for pump in pumps {
      group.enter()
      pump.run(
        stopped: { stopRequested.withLock { $0 } },
        onFailedAppend: { [weak self] in self?.stop() },
        done: { group.leave() })
    }
    group.notify(queue: .global(qos: .userInitiated), execute: whenDone)
  }

  /// Ends every pump: each marks its sink finished at once, also one that waits for its sink.
  func stop() {
    stopRequested.withLock { $0 = true }
    for pump in pumps { pump.end() }
  }
}
