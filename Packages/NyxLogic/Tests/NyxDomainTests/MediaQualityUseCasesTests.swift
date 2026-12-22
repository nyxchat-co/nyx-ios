import Testing
import os

@testable import NyxDomain

/// `GetMediaQualityUseCase` and `SetMediaQualityUseCase` (`docs/protocols/attachments.md`, "On the
/// device"): nyx-android's `MediaQualityUseCases`, which hand the level to the repository and back.
@Suite
struct MediaQualityUseCasesTests {
  @Test("should read the level the repository holds")
  func reads() throws {
    let repository = HeldMediaQuality(.hd)

    #expect(try GetMediaQualityUseCase(repository: repository)() == .hd)
  }

  @Test("should hand the chosen level to the repository")
  func writes() throws {
    let repository = HeldMediaQuality(.standard)

    try SetMediaQualityUseCase(repository: repository)(.hd)

    #expect(repository.stored == .hd)
    #expect(repository.writes == [.hd])
  }

  @Test("should let a failed read and a failed write through, changing nothing")
  func failures() {
    let repository = HeldMediaQuality(.standard)
    repository.fails = true

    #expect(throws: HeldMediaQuality.Failure.self) {
      try GetMediaQualityUseCase(repository: repository)()
    }
    #expect(throws: HeldMediaQuality.Failure.self) {
      try SetMediaQualityUseCase(repository: repository)(.hd)
    }
    #expect(repository.stored == .standard)
  }

  @Test("the level before the user chooses is Standard, and the two levels are all there are")
  func levels() {
    #expect(MediaQuality.default == .standard)
    #expect(MediaQuality.allCases == [.standard, .hd])
    #expect(MediaQuality.allCases.map(\.rawValue) == ["STANDARD", "HD"])
  }
}

/// A `MediaQualityRepository` over one level in memory.
private final class HeldMediaQuality: MediaQualityRepository, @unchecked Sendable {
  struct Failure: Error {}

  private struct State {
    var stored: MediaQuality
    var writes: [MediaQuality] = []
    var fails = false
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ stored: MediaQuality) {
    state = OSAllocatedUnfairLock(initialState: State(stored: stored))
  }

  var stored: MediaQuality { state.withLock { $0.stored } }
  var writes: [MediaQuality] { state.withLock { $0.writes } }
  var fails: Bool {
    get { state.withLock { $0.fails } }
    set { state.withLock { $0.fails = newValue } }
  }

  func quality() throws -> MediaQuality {
    try state.withLock {
      if $0.fails { throw Failure() }
      return $0.stored
    }
  }

  func setQuality(_ quality: MediaQuality) throws {
    try state.withLock {
      if $0.fails { throw Failure() }
      $0.stored = quality
      $0.writes.append(quality)
    }
  }
}
