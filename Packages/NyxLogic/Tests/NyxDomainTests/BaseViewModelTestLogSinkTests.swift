import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// A view model made the way a feature module makes one, with a log category only.
@MainActor
private final class CategoryViewModel: BaseViewModel {
  init() {
    super.init(logCategory: .contacts)
  }

  func say(_ message: String) {
    log.debug(message)
  }
}

/// The test sink of `BaseViewModel`, through which a feature module's tests read what its view
/// models log.
@MainActor
struct BaseViewModelTestLogSinkTests {
  @Test("a view model made while the test sink is bound logs to it, for good")
  func logsToBoundSink() {
    let sink = RecordingLogSink()
    let viewModel = BaseViewModel.$testLogSink.withValue(sink) { CategoryViewModel() }

    viewModel.say("after the binding")

    #expect(sink.entries.map(\.message) == ["after the binding"])
    #expect(sink.entries.map(\.level) == [.debug])
  }

  @Test("a view model made with no sink bound does not log to one")
  func noSinkByDefault() {
    let sink = RecordingLogSink()
    _ = BaseViewModel.$testLogSink.withValue(sink) { CategoryViewModel() }
    let viewModel = CategoryViewModel()

    viewModel.say("unbound")

    #expect(sink.entries.isEmpty)
    #expect(BaseViewModel.testLogSink == nil)
  }
}
