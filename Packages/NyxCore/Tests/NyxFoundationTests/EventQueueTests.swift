import Testing

@testable import NyxFoundation

@Suite(.timeLimit(.minutes(1)))
struct EventQueueTests {
  @Test("a reader gets the newest events that waited, and one after it those since")
  func readersFollowEachOther() async {
    let events = EventQueue<Int>(limit: 2)
    for value in 1...3 { events.send(value) }

    let (taken, take) = AsyncStream.makeStream(of: Int.self)
    let first = Task { for await value in events.read() { take.yield(value) } }
    var seen = taken.makeAsyncIterator()
    #expect(await [seen.next(), seen.next()] == [2, 3])
    first.cancel()
    await first.value
    events.send(4)

    var second = events.read().makeAsyncIterator()
    #expect(await second.next() == 4)
  }

  @Test("a new reader ends the one before it, whose end leaves the new one reading")
  func newReaderTakesOver() async {
    let events = EventQueue<Int>(limit: 1)
    var first = events.read().makeAsyncIterator()
    var second = events.read().makeAsyncIterator()

    #expect(await first.next() == nil)
    events.send(1)
    #expect(await second.next() == 1)
  }
}
