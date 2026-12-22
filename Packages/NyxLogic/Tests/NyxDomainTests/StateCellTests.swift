import Testing

@testable import NyxDomain

/// `StateCell`: the current value first, then each change in order; and an observer whose task is
/// cancelled while another thread sets the value ends without holding either up. A cancel ends the
/// reader's stream under the reader's task lock, which a yield to that reader takes too: yielding
/// under the cell's own lock, which the stream's end takes, deadlocked the two.
@Suite(.timeLimit(.minutes(1)))
struct StateCellTests {
  @Test("should hand an observer the current value, then each change in order")
  func observesInOrder() async {
    let cell = StateCell(0)
    let values = cell.observe()
    var iterator = values.makeAsyncIterator()
    #expect(await iterator.next() == 0)

    cell.value = 1
    #expect(await iterator.next() == 1)
    #expect(cell.compareAndSet(expected: 1, newValue: 2))
    #expect(await iterator.next() == 2)
    #expect(!cell.compareAndSet(expected: 1, newValue: 3))
    #expect(cell.value == 2)
  }

  @Test("should end readers cancelled while values are set, with no deadlock")
  func cancelsReadersWhileSetting() async {
    let cell = StateCell(0)
    for round in 0..<300 {
      // Given - a reader waiting for the next value
      let reader = Task {
        for await _ in cell.observe() {}
      }
      // When - it is cancelled while another task sets value after value
      let writer = Task {
        for step in 1...40 {
          cell.value = round * 40 + step
          _ = cell.compareAndSet(expected: round * 40 + step, newValue: round * 40 + step)
        }
      }
      await Task.yield()
      reader.cancel()

      // Then - both end
      await writer.value
      await reader.value
    }
    #expect(cell.value == 300 * 40)
  }
}
