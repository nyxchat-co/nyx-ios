import NyxDomain
import Testing

@testable import NyxData

/// `OnboardingRepositoryImpl`, the onboarding flow's data held in memory, which nyx-android does
/// not test: each value as set, the empty name and avatar as none, and every value cleared.
@Suite(.timeLimit(.minutes(1)))
struct OnboardingRepositoryImplTests {
  private let repository = OnboardingRepositoryImpl()

  @Test("holds nothing until a value is set")
  func startsEmpty() async throws {
    #expect(try await repository.getPin() == nil)
    #expect(try await !repository.isBiometricsEnabled())
    #expect(try await repository.getDisplayName() == nil)
    #expect(try await repository.getAvatar() == nil)
  }

  @Test("holds the PIN record and the biometrics choice as set")
  func holdsPinAndBiometrics() async throws {
    try await repository.setPin("record")
    try await repository.setBiometricsEnabled(true)

    #expect(try await repository.getPin() == "record")
    #expect(try await repository.isBiometricsEnabled())

    try await repository.setBiometricsEnabled(false)
    #expect(try await !repository.isBiometricsEnabled())
  }

  @Test("setUserInfo sets the name and the avatar together")
  func setsUserInfo() async throws {
    try await repository.setUserInfo(displayName: "Ana", avatar: "avatar_1")

    #expect(try await repository.getDisplayName() == "Ana")
    #expect(try await repository.getAvatar() == "avatar_1")
  }

  @Test("setDisplayName and setAvatar set one value each")
  func setsNameAndAvatarApart() async throws {
    try await repository.setUserInfo(displayName: "Ana", avatar: "avatar_1")

    try await repository.setDisplayName("Bob")
    #expect(try await repository.getDisplayName() == "Bob")
    #expect(try await repository.getAvatar() == "avatar_1")

    try await repository.setAvatar("avatar_2")
    #expect(try await repository.getDisplayName() == "Bob")
    #expect(try await repository.getAvatar() == "avatar_2")
  }

  @Test("an empty name or avatar reads as none, a blank one as itself")
  func emptyReadsAsNone() async throws {
    try await repository.setUserInfo(displayName: "Ana", avatar: "avatar_1")
    try await repository.setUserInfo(displayName: "", avatar: "")

    #expect(try await repository.getDisplayName() == nil)
    #expect(try await repository.getAvatar() == nil)

    try await repository.setDisplayName(" ")
    #expect(try await repository.getDisplayName() == " ")
  }

  @Test("clearData clears every value")
  func clearDataClearsAll() async throws {
    try await fill()

    try await repository.clearData()

    try await startsEmpty()
  }

  @Test("clearAll clears every value, as clearData does")
  func clearAllClearsAll() async throws {
    try await fill()

    try await repository.clearAll()

    try await startsEmpty()
  }

  @Test("each instance holds its own values")
  func instancesAreSeparate() async throws {
    try await fill()

    #expect(try await OnboardingRepositoryImpl().getPin() == nil)
  }

  private func fill() async throws {
    try await repository.setPin("record")
    try await repository.setBiometricsEnabled(true)
    try await repository.setUserInfo(displayName: "Ana", avatar: "avatar_1")
  }
}
