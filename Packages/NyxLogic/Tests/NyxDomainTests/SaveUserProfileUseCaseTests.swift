import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `SaveUserProfileUseCase`: the display name is checked before anything is stored, saved trimmed,
/// and the avatar only when there is one. Ported from nyx-android's `SaveUserProfileUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct SaveUserProfileUseCaseTests {
  private static let maxLength = AppConstants.Validation.maxDisplayNameLength
  private let onboardingRepository = FakeOnboardingRepository()

  private func saveUserProfile(displayName: String, avatar: String?) async
    -> SaveUserProfileUseCase.Result
  {
    await SaveUserProfileUseCase(onboardingRepository: onboardingRepository)(
      .init(displayName: displayName, avatar: avatar))
  }

  private var avatarWrites: [FakeOnboardingRepository.Call] {
    onboardingRepository.calls.filter {
      if case .setAvatar = $0 { return true }
      return false
    }
  }

  private var nameWrites: [FakeOnboardingRepository.Call] {
    onboardingRepository.calls.filter {
      if case .setDisplayName = $0 { return true }
      return false
    }
  }

  @Test("valid profile with display name and avatar saves successfully")
  func nameAndAvatar() async {
    let result = await saveUserProfile(
      displayName: "John Doe", avatar: "https://example.com/avatar.jpg")

    #expect(result == .success, "Complete profile should save successfully")
    #expect(
      onboardingRepository.calls == [
        .setDisplayName("John Doe"), .setAvatar("https://example.com/avatar.jpg"),
      ])
  }

  @Test(
    "a name with no avatar saves, trimmed, from one character up",
    arguments: [("Jane Smith", "Jane Smith"), ("  John Doe  ", "John Doe"), ("A", "A")])
  func nameOnly(displayName: String, saved: String) async {
    let result = await saveUserProfile(displayName: displayName, avatar: nil)

    #expect(result == .success)
    #expect(onboardingRepository.calls == [.setDisplayName(saved)])
  }

  @Test("empty display name prevents profile saving")
  func emptyName() async {
    let result = await saveUserProfile(displayName: "", avatar: "https://example.com/avatar.jpg")

    #expect(result == .error(message: "Display name cannot be empty"))
    #expect(nameWrites.isEmpty)
    #expect(avatarWrites.isEmpty)
  }

  @Test("blank display name (spaces only) prevents profile saving")
  func blankName() async {
    let result = await saveUserProfile(displayName: "   ", avatar: nil)

    #expect(result == .error(message: "Display name cannot be empty"))
    #expect(nameWrites.isEmpty)
  }

  @Test("display name exceeding length limit is rejected")
  func tooLong() async {
    let result = await saveUserProfile(
      displayName: String(repeating: "A", count: Self.maxLength + 1), avatar: nil)

    #expect(result == .error(message: "Display name is too long"))
    #expect(nameWrites.isEmpty)
  }

  @Test("display name at maximum length limit is accepted")
  func atTheLimit() async {
    let maxLengthName = String(repeating: "A", count: Self.maxLength)

    let result = await saveUserProfile(displayName: maxLengthName, avatar: nil)

    #expect(result == .success, "Max length display name should save")
    #expect(onboardingRepository.calls == [.setDisplayName(maxLengthName)])
  }

  @Test("repository storage error is handled gracefully")
  func storageError() async {
    onboardingRepository.stub {
      $0.setDisplayName = { _ in throw TestFailure("Database connection failed") }
    }

    let result = await saveUserProfile(displayName: "John Doe", avatar: nil)

    #expect(result == .error(message: "Database connection failed"))
  }

  @Test("avatar storage error is handled gracefully")
  func avatarError() async {
    // The display name saves, the avatar fails
    onboardingRepository.stub { $0.setAvatar = { _ in throw TestFailure("Avatar upload failed") } }

    let result = await saveUserProfile(
      displayName: "John Doe", avatar: "https://example.com/avatar.jpg")

    #expect(result == .error(message: "Avatar upload failed"))
  }

  @Test("unknown error provides fallback message")
  func messagelessError() async {
    onboardingRepository.stub { $0.setDisplayName = { _ in throw MessagelessFailure() } }

    let result = await saveUserProfile(displayName: "John Doe", avatar: nil)

    #expect(result == .error(message: "Failed to save user profile"))
  }

  @Test("validation occurs before any storage operations")
  func validatesFirst() async {
    let result = await saveUserProfile(displayName: "", avatar: "https://example.com/avatar.jpg")

    #expect(result == .error(message: "Display name cannot be empty"))
    #expect(onboardingRepository.calls.isEmpty)
  }

  @Test("should measure the length before trimming and in UTF-16 code units, as Kotlin does")
  func lengthIsKotlins() async {
    // The longest name less one, inside two spaces, is over the limit before the trim; one emoji is
    // two code units
    let padded = " " + String(repeating: "A", count: Self.maxLength - 1) + " "
    let emoji = String(repeating: "A", count: Self.maxLength - 1) + "😀"

    #expect(
      await saveUserProfile(displayName: padded, avatar: nil)
        == .error(message: "Display name is too long"))
    #expect(
      await saveUserProfile(displayName: emoji, avatar: nil)
        == .error(message: "Display name is too long"))
  }

  @Test("should report a cancellation as an error, as Android's catch-all does")
  func cancellationIsAnError() async {
    onboardingRepository.stub { $0.setDisplayName = { _ in throw CancellationError() } }

    let result = await saveUserProfile(displayName: "John Doe", avatar: nil)

    #expect(result == .error(message: "Failed to save user profile"))
  }
}
