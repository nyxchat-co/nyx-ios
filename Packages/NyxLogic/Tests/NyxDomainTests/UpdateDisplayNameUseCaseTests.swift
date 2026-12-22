import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// Every branch of `UpdateDisplayNameUseCase`. Ported from nyx-android's
/// `UpdateDisplayNameUseCaseTest`.
///
/// The interesting case is the non-ASCII one: the rule is deliberately onboarding's, so a name
/// created at setup can always be edited.
@Suite(.timeLimit(.minutes(1)))
struct UpdateDisplayNameUseCaseTests {
  private let outbox = FakeControlOutboxRepository()

  private func updateDisplayName(_ name: String) async throws -> UpdateDisplayNameUseCase.Result {
    try await UpdateDisplayNameUseCase(
      controlOutbox: outbox, flush: FlushControlOutboxUseCase(repository: outbox))(
        .init(displayName: name))
  }

  @Test("should persist the trimmed name when it is valid")
  func persistsTrimmed() async throws {
    let result = try await updateDisplayName("  Mark Anderson  ")

    #expect(result == .success)
    #expect(outbox.calls.first == .setDisplayName("Mark Anderson"))
  }

  @Test("should accept a non-ASCII name so onboarding names stay editable")
  func acceptsNonASCII() async throws {
    // Given a name the onboarding screen accepted
    let name = "José Álvarez"

    let result = try await updateDisplayName(name)

    #expect(result == .success)
    #expect(outbox.calls.first == .setDisplayName(name))
  }

  @Test("should reject a blank name without touching the repository")
  func rejectsBlank() async throws {
    let result = try await updateDisplayName("   ")

    #expect(result == .invalid(.empty))
    #expect(outbox.calls.isEmpty)
  }

  @Test("should reject a name longer than the onboarding cap")
  func rejectsTooLong() async throws {
    // Given one character over the limit
    let tooLong = String(repeating: "a", count: UpdateDisplayNameUseCase.maxLength + 1)

    let result = try await updateDisplayName(tooLong)

    #expect(result == .invalid(.tooLong))
    #expect(outbox.calls.isEmpty)
  }

  @Test("should accept a name exactly at the cap")
  func acceptsAtTheCap() async throws {
    let atLimit = String(repeating: "a", count: UpdateDisplayNameUseCase.maxLength)

    let result = try await updateDisplayName(atLimit)

    #expect(result == .success)
    #expect(outbox.calls.first == .setDisplayName(atLimit))
  }

  @Test("should return Error when the repository throws")
  func repositoryThrows() async throws {
    outbox.stub { $0.setDisplayName = { _ in throw TestFailure("disk full") } }

    let result = try await updateDisplayName("Mark Anderson")

    #expect(result == .error(message: "disk full"))
  }

  @Test("should return Error when the revision can no longer move on")
  func refusedRevision() async throws {
    outbox.stub { $0.setDisplayName = { _ in false } }

    let result = try await updateDisplayName("Mark Anderson")

    #expect(result == .error(message: "The name can no longer be revised"))
  }

  // MARK: Not on Android

  @Test("should rethrow cancellation from updateDisplayName")
  func rethrowsCancellation() async {
    outbox.stub { $0.setDisplayName = { _ in throw CancellationError() } }

    await #expect(throws: CancellationError.self) { try await updateDisplayName("Mark Anderson") }
  }

  @Test("should fall back to its own text for an error without a message")
  func messagelessError() async throws {
    outbox.stub { $0.setDisplayName = { _ in throw MessagelessFailure() } }

    let result = try await updateDisplayName("Mark Anderson")

    #expect(result == .error(message: "Failed to update the display name"))
  }
}
