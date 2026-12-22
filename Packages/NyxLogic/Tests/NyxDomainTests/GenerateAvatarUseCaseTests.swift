import CoreGraphics
import Foundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `GenerateAvatarUseCase`. Ported from nyx-android's `GenerateAvatarUseCaseTest`, each case under
/// its name there, over a stub of `AvatarRepository` where Android mocks it; the last case is
/// iOS's own: a cancellation goes through, where Android's catch-all would make it an error.
@Suite(.timeLimit(.minutes(1)))
struct GenerateAvatarUseCaseTests {
  private let avatarRepository = StubAvatarRepository()
  private let image = TestImages.encodeImage()

  private var useCase: GenerateAvatarUseCase {
    GenerateAvatarUseCase(avatarRepository: avatarRepository)
  }

  @Test("successful avatar generation returns success result")
  func successfulGeneration() async throws {
    // Given - Repository returns valid bitmap
    avatarRepository.answer = .image(image)

    // When - Use case is invoked
    let result = try await useCase(seed: "test-user-123", size: 128)

    // Then - Should return success with bitmap
    #expect(result == .success(image))
    #expect(avatarRepository.calls == [.init(seed: "test-user-123", size: 128)])
  }

  @Test("repository returns null bitmap results in error")
  func nilImageIsAnError() async throws {
    // Given - Repository returns null
    avatarRepository.answer = .none

    // When - Use case is invoked
    let result = try await useCase(seed: "test-user-456", size: 96)

    // Then - Should return error
    #expect(result == .error(message: "Failed to generate avatar"))
    #expect(avatarRepository.calls == [.init(seed: "test-user-456", size: 96)])
  }

  @Test("repository throws exception results in error")
  func throwIsAnError() async throws {
    // Given - Repository throws exception
    avatarRepository.answer = .failure(MessageError(message: "Network error"))

    // When - Use case is invoked
    let result = try await useCase(seed: "test-user-789", size: 64)

    // Then - Should return error with exception message
    guard case .error(let message) = result else {
      Issue.record("not an error: \(result)")
      return
    }
    #expect(message.contains("Network error"))
    #expect(message == "Avatar generation failed: Network error")
  }

  @Test("uses default size when not specified")
  func defaultSize() async throws {
    // Given - Repository configured for default size
    avatarRepository.answer = .image(image)

    // When - Use case called without size parameter
    let result = try await useCase(seed: "test-user-default")

    // Then - Should use default size of 128
    #expect(result == .success(image))
    #expect(avatarRepository.calls == [.init(seed: "test-user-default", size: 128)])
  }

  @Test("deterministic generation produces consistent results for same seed")
  func sameSeedTwice() async throws {
    // Given - Same seed used multiple times
    avatarRepository.answer = .image(image)

    // When - Use case called multiple times with same seed
    let result1 = try await useCase(seed: "consistent-user", size: 100)
    let result2 = try await useCase(seed: "consistent-user", size: 100)

    // Then - Both should succeed (repository behavior should be consistent)
    #expect(result1 == .success(image))
    #expect(result2 == .success(image))
    #expect(avatarRepository.calls.count == 2)
  }

  @Test("a cancellation goes through instead of becoming an error result")
  func cancellationGoesThrough() async throws {
    avatarRepository.answer = .failure(CancellationError())

    await #expect(throws: CancellationError.self) {
      _ = try await useCase(seed: "test-user-cancelled", size: 128)
    }
  }

  /// An error whose message is `message`, as Kotlin's `RuntimeException(message)`.
  private struct MessageError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
  }
}

/// `AvatarRepository` answering every `generateAvatar` with `answer`, recording each call.
private final class StubAvatarRepository: AvatarRepository {
  struct Call: Equatable {
    var seed: String
    var size: Int
  }

  enum Answer: Sendable {
    case image(CGImage)
    case none
    case failure(any Error)
  }

  private let state = OSAllocatedUnfairLock(initialState: (answer: Answer.none, calls: [Call]()))

  var answer: Answer {
    get { state.withLock { $0.answer } }
    set { state.withLock { $0.answer = newValue } }
  }

  var calls: [Call] { state.withLock { $0.calls } }

  func generateAvatar(seed: String, size: Int) async throws -> CGImage? {
    let answer = state.withLock { state in
      state.calls.append(Call(seed: seed, size: size))
      return state.answer
    }
    switch answer {
    case .image(let image): return image
    case .none: return nil
    case .failure(let error): throw error
    }
  }

  func clearCache() {}
}

extension TestImages {
  /// A 2 × 2 red image, the bitmap the repository answers with.
  fileprivate static func encodeImage() -> CGImage {
    TestBitmap(width: 2, height: 2, color: Color.red).cgImage()
  }
}
