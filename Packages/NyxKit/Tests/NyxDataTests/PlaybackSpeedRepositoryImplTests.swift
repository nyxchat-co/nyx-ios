import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData

/// `PlaybackSpeedRepositoryImpl` (`docs/protocols/attachments.md`, "On the device"), ported from
/// nyx-android's `PlaybackSpeedRepositoryImplTest` over the same in-memory preferences: the speed
/// the user chose outlives the process, and a damaged entry is as good as none.
@Suite
struct PlaybackSpeedRepositoryImplTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private var repository: PlaybackSpeedRepositoryImpl {
    PlaybackSpeedRepositoryImpl(preferences: preferences)
  }

  @Test("should read as never chosen before the user picks a speed")
  func neverChosen() throws {
    #expect(try repository.speed() == nil)
  }

  @Test("should give back the speed that was set, to a repository built later")
  func givesBackTheSpeed() throws {
    try repository.setSpeed(2)

    #expect(try PlaybackSpeedRepositoryImpl(preferences: preferences).speed() == 2)
  }

  @Test("should read a damaged entry as never chosen")
  func damagedEntry() throws {
    try preferences.putString("voice_playback_speed", "fast")

    #expect(try repository.speed() == nil)
  }

  @Test("should store the speed as text under the key the backup carries")
  func storedAsText() throws {
    try repository.setSpeed(1.5)

    #expect(preferences.values == ["voice_playback_speed": "1.5"])
  }

  @Test("the use cases read and write through the repository")
  func useCases() throws {
    let get = GetPlaybackSpeedUseCase(repository: repository)
    let set = SetPlaybackSpeedUseCase(repository: repository)

    #expect(try get() == nil)
    try set(1.5)
    #expect(try get() == 1.5)
  }
}
