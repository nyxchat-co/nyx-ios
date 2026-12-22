import NyxTestSupport
import Testing

@testable import NyxPush

/// Pins the resumptions as `PushResumedSignal` hands them out: every reader
/// taken by then gets each, a reader that has not asked yet keeps one, and a reader that ended is
/// let go. nyx-android tests its `MutableSharedFlow` only through `PushRegistrarTest` and
/// `ReadvertiseClosingAndWakeTest`, which this port runs too; these cases pin what the stream adds.
@Suite(.timeLimit(.minutes(1)))
struct PushResumedSignalTests {
  @Test("should signal every reader taken by then, each once")
  func everyReader() async {
    let signal = PushResumedSignal()
    var first = signal.resumed.makeAsyncIterator()
    var second = signal.resumed.makeAsyncIterator()

    // When - a resumption before either reader asks
    signal.signalResumed()

    // Then - each kept it
    #expect(await first.next() != nil)
    #expect(await second.next() != nil)
    #expect(signal.signalCount == 1)
    #expect(signal.readerCount == 2)
  }

  @Test("should let go of a reader whose stream ended")
  func releasesEndedReader() async {
    let signal = PushResumedSignal()
    let reader = Task {
      for await _ in signal.resumed {}
    }
    #expect(await waitUntil { signal.readerCount == 1 })

    // When
    reader.cancel()
    await reader.value

    // Then
    #expect(await waitUntil { signal.readerCount == 0 })
  }
}
