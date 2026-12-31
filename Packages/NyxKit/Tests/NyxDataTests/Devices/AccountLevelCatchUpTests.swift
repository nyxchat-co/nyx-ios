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

  init() throws {
    storage = try TestDatabase()
  }

  private func run(at level: PrivacyLevel = .tor) async -> [String] {
    done.withLock { $0 = [] }
    await AccountLevelCatchUp(
      devices: storage.deviceStore, level: { level },
      takeOver: { [done] taken in done.withLock { $0.append("take \(taken.backupName)") } },
      tell: { [done] in done.withLock { $0.append("tell") } }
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
