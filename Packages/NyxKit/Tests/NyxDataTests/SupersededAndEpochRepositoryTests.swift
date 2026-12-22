import NyxDomain
import NyxFoundation
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData

/// `DeviceEpochRepositoryImpl` and `AccountSupersededRepositoryImpl` over real `SecurePreferences`
/// on an in-memory Keychain: the keys and the 4001 flag of nyx-android's two repositories.
@Suite(.timeLimit(.minutes(1)))
struct SupersededAndEpochRepositoryTests {
  private let keychain = PreferencesKeychain()
  private let logs = RecordingLogSink()

  private func epochRepository() -> DeviceEpochRepositoryImpl {
    DeviceEpochRepositoryImpl(preferences: securePreferences(keychain))
  }

  private func supersededRepository() -> AccountSupersededRepositoryImpl {
    AccountSupersededRepositoryImpl(
      preferences: securePreferences(keychain), log: logs.log(.websocket))
  }

  // MARK: - The device epoch

  @Test("an install that never restored has no device epoch")
  func noEpoch() throws {
    #expect(try epochRepository().get() == nil)
  }

  @Test("a stored device epoch is read back, under Android's key")
  func epochRoundTrip() throws {
    let repository = epochRepository()

    try repository.set(1_700_000_000_123)

    #expect(try repository.get() == 1_700_000_000_123)
    #expect(keychain.values["device_epoch"] == .integer(1_700_000_000_123))
  }

  @Test("a stored epoch of zero or below reads as none")
  func epochBelowOneIsNone() throws {
    try epochRepository().set(0)

    #expect(try epochRepository().get() == nil)
  }

  @Test("a device epoch that cannot be read throws and is never none")
  func unreadableEpoch() throws {
    try epochRepository().set(5)
    keychain.refuseEverything(true)

    // A repository of a process that started with the Keychain refusing it
    let repository = epochRepository()
    #expect(throws: (any Error).self) { try repository.get() }
  }

  // MARK: - The superseded flag

  @Test("an account that was never superseded reads false")
  func notSuperseded() {
    #expect(!supersededRepository().isSuperseded)
  }

  @Test("marking the account superseded stores the flag under Android's key")
  func markStores() {
    let repository = supersededRepository()

    repository.markSuperseded()

    #expect(repository.isSuperseded)
    #expect(keychain.values["account_superseded"] == .integer(1))
  }

  @Test("the flag survives a restart")
  func flagSurvivesRestart() {
    supersededRepository().markSuperseded()

    #expect(supersededRepository().isSuperseded)
  }

  @Test("the in-memory read shows what this process holds, and does not read the store")
  func inMemoryRead() {
    supersededRepository().markSuperseded()
    let repository = supersededRepository()

    #expect(!repository.isSupersededInMemory, "a stored flag nothing has loaded yet")
    #expect(repository.isSuperseded)
    #expect(repository.isSupersededInMemory)
  }

  @Test("the flag stream starts at the current value and follows the change")
  func flagStream() async {
    let repository = supersededRepository()
    var values: [Bool] = []
    let stream = repository.observeIsSuperseded()

    Task {
      try? await Task.sleep(for: .milliseconds(50))
      repository.markSuperseded()
    }
    for await value in stream {
      values.append(value)
      if value { break }
    }

    #expect(values == [false, true])
  }

  @Test("a refused write still sets the flag for this process, and logs the error type")
  func refusedWriteKeepsFlag() {
    let repository = supersededRepository()
    keychain.refuseEverything(true)

    repository.markSuperseded()

    #expect(repository.isSuperseded)
    #expect(logs.messages.contains { $0.contains("The superseded flag could not be stored") })
  }

  @Test("a flag that cannot be read yet is read again on the next access")
  func unreadableFlagIsReadAgain() {
    supersededRepository().markSuperseded()
    let repository = supersededRepository()
    keychain.refuseEverything(true)
    #expect(!repository.isSuperseded)

    keychain.refuseEverything(false)

    #expect(repository.isSuperseded)
  }

  // MARK: - The reset after an erase

  @Test("a reset after the erase reads false again, in memory and for an observer")
  func resetAfterTheErase() async {
    let repository = supersededRepository()
    repository.markSuperseded()
    var values = repository.observeIsSuperseded().makeAsyncIterator()
    #expect(await values.next() == true)
    try? keychain.delete(account: SecurePreferences.account)

    repository.reset()

    #expect(!repository.isSuperseded)
    #expect(await values.next() == false)
  }

  @Test("a reset reads the store again, so a flag the erase could not delete still reads true")
  func resetKeepsAStoredFlag() {
    let repository = supersededRepository()
    repository.markSuperseded()

    repository.reset()

    #expect(repository.isSuperseded)
  }
}
