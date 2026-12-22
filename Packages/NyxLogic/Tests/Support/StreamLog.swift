/// Every element a stream gives from the moment the log is made: Android's
/// `backgroundScope.launch { flow.toList(list) }`. A view model's events and transient messages end
/// when it goes, so a test that lets the view model go sees every element it sent: what Android's
/// `verify(never())` and an empty collected list check. The chat and the attachment viewer tests
/// read their view models' events with it.
@MainActor
public final class StreamLog<Element: Sendable> {
  public private(set) var elements: [Element] = []
  public private(set) var isFinished = false
  private var task: Task<Void, Never>?

  public init(_ stream: AsyncStream<Element>) {
    task = Task { @MainActor [weak self] in
      for await element in stream {
        self?.elements.append(element)
      }
      self?.isFinished = true
    }
  }

  deinit { task?.cancel() }

  /// Waits until `count` elements are in the log.
  public func waitFor(count: Int) async -> Bool {
    await waitUntil { elements.count >= count }
  }

  /// Waits for the stream to end, after the test has let the view model go.
  public func waitForEnd() async -> Bool {
    await waitUntil { isFinished }
  }
}
