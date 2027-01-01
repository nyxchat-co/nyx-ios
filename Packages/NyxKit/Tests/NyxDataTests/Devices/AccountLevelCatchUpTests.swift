import NyxDomain
import NyxPersistence
import Testing
import os

@testable import NyxData

/// What a session's start finishes of the account's level.
@Suite(.timeLimit(.minutes(1)))
struct AccountLevelCatchUpTests {
  private let storage: TestDatabase
  private let done = OSAllocatedUnfairLock(initialState: [String]())
  private let relinks = OSAllocatedUnfairLock(initialState: 0)

  init() throws {
    storage = try TestDatabase()
  }

  private func run(
    at level: PrivacyLevel = .tor, taking result: PrivacyLevelResult = .applied
  ) async -> [String] {
    done.withLock { $0 = [] }
    await AccountLevelCatchUp(
      devices: storage.deviceStore, level: { level },
      takeOver: { [done] taken in
        done.withLock { $0.append("take \(taken.backupName)") }
        return result
      },
      tell: { [done] in done.withLock { $0.append("tell") } },
      finishRelink: { [relinks] in relinks.withLock { $0 += 1 } }
    ).run()
    return done.withLock { $0 }
  }

  private func pair(main: Bool) async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "d2", platform: "ios", main: main, linkOurDid: "o", linkPeerDid: "p"))
  }

  @Test("an account of one device has nothing to finish")
  func alone() async {
    #expect(await run() == [])
  }

  @Test("a linked device takes over the level it holds for its main device")
  func linked() async throws {
    try await pair(main: true)
    #expect(await run() == [])

    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    try await storage.deviceStore.noteRaisedLevel(maximum, rev: 1)

    #expect(await run() == ["take maximum"])
  }

  @Test("the main device takes a raise it could not take, until it is in force and stored")
  func untaken() async throws {
    try await pair(main: false)
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    let medium = try #require(PrivacyLevel.allCases.firstIndex(of: .tor))
    try await storage.deviceStore.noteSentLevel(medium)
    try await storage.deviceStore.noteUntakenLevel(maximum)

    #expect(await run(taking: .failed) == ["take maximum"])
    #expect(await run(taking: .notSaved) == ["take maximum"])
    // In force, but not written: the takeover says so, and it stays
    #expect(await run(at: .maximum, taking: .notSaved) == ["take maximum", "tell"])
    #expect(try await storage.deviceStore.untakenLevel() == maximum)

    // In force and stored: let go
    #expect(await run(at: .maximum) == ["take maximum", "tell"])
    #expect(try await storage.deviceStore.untakenLevel() == nil)
    #expect(await run() == [])
  }

  @Test(
    "only the main device of an account with another finishes an unlink", arguments: [true, false])
  func unlinkIsTheMainDevices(linked: Bool) async throws {
    _ = await run()
    #expect(relinks.withLock { $0 } == 0)

    try await pair(main: linked)
    _ = await run()

    #expect(relinks.withLock { $0 } == (linked ? 0 : 1))
  }

  @Test("the main device tells the level it has not told, or told otherwise")
  func main() async throws {
    try await pair(main: false)
    #expect(await run() == ["tell"])

    let medium = try #require(PrivacyLevel.allCases.firstIndex(of: .tor))
    try await storage.deviceStore.noteSentLevel(medium)

    #expect(await run(at: .tor) == [])
    #expect(await run(at: .maximum) == ["tell"])
  }
}
