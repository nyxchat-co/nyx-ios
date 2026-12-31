import Foundation
import NyxNetwork
import NyxSecurity
import Testing
import os

@testable import NyxData

/// The switch of the offer of Standard and its way back over the preferences the app has: each is
/// one write of the Keychain item, so an app that dies leaves neither the level nor the way back
/// without the other.
@Suite(.timeLimit(.minutes(1)))
struct StandardSwitchWriteTests {
  private final class CountingKeychain: KeychainStoring {
    private let state = OSAllocatedUnfairLock(
      initialState: (items: [String: Data](), commits: 0))

    var commits: Int { state.withLock { $0.commits } }

    func read(account: String) throws -> Data? { state.withLock { $0.items[account] } }

    func add(_ value: Data, account: String) throws -> Bool {
      state.withLock { state in
        guard state.items[account] == nil else { return false }
        state.items[account] = value
        state.commits += 1
        return true
      }
    }

    func write(_ value: Data, account: String) throws {
      state.withLock { state in
        state.items[account] = value
        state.commits += 1
      }
    }

    func delete(account: String) throws { state.withLock { $0.items[account] = nil } }

    func deleteAll() throws { state.withLock { $0.items = [:] } }
  }

  @Test("the new level and the way back reach the Keychain in one commit")
  func oneCommit() {
    let keychain = CountingKeychain()
    let store = MediatorRouteStore(
      preferences: UserAutoDownloadPreferences(
        preferences: SecurePreferences(keychain: keychain)))
    #expect(store.chooseInitialLevel(.tor))
    let before = keychain.commits

    #expect(store.setLevel(.standard, leaving: .tor))
    #expect(keychain.commits == before + 1)
    #expect(store.returnLevel() == .tor)

    #expect(store.setLevel(.tor))
    #expect(keychain.commits == before + 2)
  }
}
