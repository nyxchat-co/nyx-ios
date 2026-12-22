import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// What a test's closures record on the main actor.
@MainActor
private final class Recorder<Value> {
  var values: [Value] = []

  func append(_ value: Value) {
    values.append(value)
  }
}

/// Navia's error as the layers above see it: named by its case, with text that quotes a DID.
private struct QuotingNameOnlyError: NameOnlyError, CustomStringConvertible, LocalizedError {
  var failureName: String { "QuotingFailure" }
  var description: String { "Packing error: unknown recipient did:key:zRecipient000" }
  var errorDescription: String? { description }
}

/// A view model with nothing of its own, which counts its `onCleared()` calls.
@MainActor
private final class TestViewModel: BaseViewModel {
  var clearedCount = 0

  override func onCleared() {
    clearedCount += 1
  }
}

/// The base of the screens' view models: nyx-android's `BaseViewModel`, which has no test of its
/// own there. These pin what the onboarding view models' tests take for granted.
@MainActor
struct BaseViewModelTests {
  private let sink = RecordingLogSink()
  private let handler = RecordingErrorHandler()

  private func viewModel(handler: (any ErrorHandler)? = nil) -> TestViewModel {
    TestViewModel(log: sink.log(.onboarding), globalErrorHandler: handler)
  }

  @Test("should keep a failed job's error without a banner by default, and log its type")
  func failureWithoutBanner() async {
    // Given
    let vm = viewModel(handler: handler)

    // When
    vm.launchWithErrorHandling { throw KotlinException("boom") }
    await advanceUntilIdle(vm)

    // Then - an ordinary error's message reaches `error`, as Android's `BaseViewModel` keeps the
    // `Throwable`'s message in its `AppError`; only the type is logged
    #expect(vm.error?.kind == .unknownError)
    #expect(vm.error?.message == "boom")
    #expect(handler.errors.isEmpty)
    #expect(sink.messages(at: .warning) == ["Suppressed error banner: KotlinException"])
  }

  @Test("a name-only error reaches neither the error state nor the log with its text")
  func nameOnlyErrorKeepsItsTextOut() async {
    // Given Navia's error, whose message and description quote a DID
    let vm = viewModel(handler: handler)

    // When it fails a job without a banner, and is handled directly
    vm.launchWithErrorHandling { throw QuotingNameOnlyError() }
    await advanceUntilIdle(vm)
    let afterJob = vm.error
    vm.handleError(QuotingNameOnlyError(), showGlobalBanner: true)

    // Then - the name is the message and the error is no cause, so nothing downstream reads the DID
    #expect(afterJob?.kind == .unknownError)
    #expect(afterJob?.message == "QuotingFailure")
    #expect(afterJob?.cause == nil)
    #expect(vm.error?.message == "QuotingFailure")
    #expect(vm.error?.cause == nil)
    #expect(handler.errors.map(\.message) == ["QuotingFailure"])
    #expect(sink.messages(at: .warning) == ["Suppressed error banner: QuotingFailure"])
    #expect(sink.messages.allSatisfy { !$0.contains("did:") })
  }

  @Test("should send a failed job's error to the banner when asked")
  func failureWithBanner() async {
    // Given
    let vm = viewModel(handler: handler)

    // When
    vm.launchWithErrorHandling(showGlobalBanner: true) {
      throw AppError.networkError(message: "offline")
    }
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.error?.kind == .networkError)
    #expect(handler.errors.map(\.message) == ["offline"])
    #expect(sink.messages(at: .warning).isEmpty)
  }

  @Test("should keep an action's failure and send it to the banner")
  func showBanner() {
    let vm = viewModel(handler: handler)
    let failure = AppError.actionFailed(
      message: "Onboarding step failed", messageKey: "about_you_save_failed")

    vm.showBanner(failure)

    #expect(vm.error?.kind == .actionFailed)
    #expect(handler.errors.map(\.kind) == [.actionFailed])
  }

  @Test("should end a cancelled job quietly")
  func cancellationIsQuiet() async {
    // Given
    let vm = viewModel(handler: handler)

    // When
    vm.launchWithErrorHandling(showGlobalBanner: true) { throw CancellationError() }
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.error == nil)
    #expect(handler.errors.isEmpty)
    #expect(sink.entries.isEmpty)
  }

  @Test("should keep the error and send nothing when there is no global handler")
  func noGlobalHandler() {
    // Given
    let vm = viewModel()

    // When
    vm.handleError(AppError.databaseError())

    // Then
    #expect(vm.error?.kind == .databaseError)
    #expect(sink.entries.isEmpty)
  }

  @Test("should clear the error")
  func clearError() {
    // Given
    let vm = viewModel(handler: handler)
    vm.handleError(KotlinException("boom"))

    // When
    vm.clearError()

    // Then
    #expect(vm.error == nil)
  }

  @Test("should cancel its jobs, refuse new ones and call onCleared once when cleared")
  func clearCancelsJobs() async {
    // Given a job asleep on the clock
    let clock = TestClock()
    let vm = viewModel(handler: handler)
    let finished = Recorder<Bool>()
    vm.launchWithErrorHandling {
      try await clock.sleep(for: .seconds(1))
      finished.append(true)
    }
    #expect(await clock.waitForSleepers(1))

    // When
    vm.clear()
    let ranAfterClear = Recorder<Bool>()
    vm.launchWithErrorHandling { ranAfterClear.append(true) }
    await advanceUntilIdle(vm)
    clock.advance(by: .seconds(1))

    // Then
    #expect(vm.runningJobCount == 0)
    #expect(finished.values.isEmpty)
    #expect(ranAfterClear.values.isEmpty)
    #expect(vm.error == nil)
    #expect(vm.clearedCount == 1)
  }

  @Test("should count its running jobs")
  func runningJobCount() async {
    // Given
    let clock = TestClock()
    let vm = viewModel(handler: handler)

    // When
    vm.launchWithErrorHandling { try await clock.sleep(for: .milliseconds(10)) }
    vm.launchWithErrorHandling { try await clock.sleep(for: .milliseconds(20)) }

    // Then
    #expect(vm.runningJobCount == 2)
    #expect(await advanceUntilIdle(vm, clock: clock))
    #expect(vm.runningJobCount == 0)
    #expect(clock.now == TestClock.Instant.at(.milliseconds(20)))
  }
}

/// The one-shot events of a view model: Android's `MutableSharedFlow(replay = 0,
/// extraBufferCapacity = 1, onBufferOverflow = DROP_OLDEST)`.
struct ViewModelEventsTests {
  @Test("should drop an event sent with no subscriber")
  func dropsWithoutSubscriber() async {
    // Given
    let events = ViewModelEvents<Int>()

    // When
    events.send(1)
    let stream = events.stream
    events.send(2)

    // Then
    var iterator = stream.makeAsyncIterator()
    #expect(await iterator.next() == 2)
  }

  @Test("should give every subscriber each event")
  func fansOut() async {
    // Given
    let events = ViewModelEvents<Int>()
    let first = events.stream
    let second = events.stream

    // When
    events.send(5)

    // Then
    var firstIterator = first.makeAsyncIterator()
    var secondIterator = second.makeAsyncIterator()
    #expect(await firstIterator.next() == 5)
    #expect(await secondIterator.next() == 5)
    #expect(events.subscriberCount == 2)
  }

  @Test("should keep only the newest event a subscriber has not taken")
  func keepsNewest() async {
    // Given
    let events = ViewModelEvents<Int>()
    let stream = events.stream

    // When
    events.send(1)
    events.send(2)

    // Then
    var iterator = stream.makeAsyncIterator()
    #expect(await iterator.next() == 2)
  }

  @Test("should end the streams when it goes away")
  func finishesOnDeinit() async {
    // Given
    var events: ViewModelEvents<Int>? = ViewModelEvents<Int>()
    let stream = events?.stream

    // When
    events = nil

    // Then
    var iterator = stream?.makeAsyncIterator()
    #expect(await iterator?.next() == nil)
  }
}

/// The PIN rule of nyx-android's `ValidationRules`, and the three `toAppError` cases of its
/// `ErrorMessageConverterTest`.
struct ValidationRulesTests {
  private func messageKey(_ result: ValidationResult) -> String? {
    guard case .validationError(_, let messageKey, let field, _) = result.errorOrNull else {
      return nil
    }
    #expect(field == "pin")
    return messageKey
  }

  @Test("should accept a six-digit PIN")
  func acceptsSixDigits() {
    #expect(ValidationRules.validatePin("123456").errorOrNull == nil)
  }

  @Test("should name the string that says why a PIN is refused")
  func refusals() {
    #expect(messageKey(ValidationRules.validatePin("")) == "error_pin_required")
    #expect(messageKey(ValidationRules.validatePin("12345")) == "error_pin_invalid_length")
    #expect(messageKey(ValidationRules.validatePin("1234567")) == "error_pin_invalid_length")
    #expect(messageKey(ValidationRules.validatePin("12a456")) == "error_pin_invalid_length")
  }

  @Test("should keep an AppError as itself when converting a throwable")
  func keepsAppError() {
    // Given the error PinSetupViewModel hands to handleError
    let validationError = ValidationRules.validatePin("").errorOrNull

    // When
    let converted = validationError?.toAppError()

    // Then it keeps its type, so the banner names the real problem
    guard case .validationError(_, let messageKey, _, _) = converted else {
      Issue.record("expected a validation error, got \(String(describing: converted))")
      return
    }
    #expect(messageKey == "error_pin_required")
  }

  @Test("should still flatten a plain exception to an unknown error")
  func flattensPlainError() {
    #expect(KotlinException("boom").toAppError().kind == .unknownError)
  }

  @Test("should map a frame refused as too large to the message too long text")
  func frameTooLarge() {
    // Given a frame the socket write refused for its size
    let converted = FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432).toAppError()

    // Then it says why, rather than "Something went wrong"
    guard case .validationError(_, let messageKey, _, _) = converted else {
      Issue.record("expected a validation error, got \(converted)")
      return
    }
    #expect(messageKey == "error_message_too_long")
  }

  @Test("should map an unreachable network to a network error")
  func networkFailure() {
    #expect(URLError(.notConnectedToInternet).toAppError().kind == .networkError)
    #expect(URLError(.badServerResponse).toAppError().kind == .unknownError)
  }
}
