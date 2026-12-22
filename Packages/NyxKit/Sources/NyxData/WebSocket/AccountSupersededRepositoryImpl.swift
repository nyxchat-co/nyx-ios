import NyxDomain
import NyxFoundation
import NyxSecurity
import os

/// `AccountSupersededRepository` in the user's preferences: the port of nyx-android's
/// `data/repository/AccountSupersededRepositoryImpl.kt`, which writes the flag with `commit()`.
///
/// The stored flag is read on the first access that can read it, where Android reads it as the
/// repository is built: a Keychain that refuses the read (the device is locked before its first
/// unlock) leaves the flag false for now and the next access reads again, so one failed read
/// does not hide a 4001 close for the rest of the process. A flag that was set is cleared by
/// erasing the app, which `reset()` then follows.
public final class AccountSupersededRepositoryImpl: AccountSupersededRepository {
  /// The preference key of the flag, byte for byte Android's.
  public static let key = "account_superseded"

  private let preferences: SecurePreferences
  private let state = StateCell(false)
  private let loaded = OSAllocatedUnfairLock(initialState: false)
  private let log: NyxLog

  public convenience init(preferences: SecurePreferences) {
    self.init(preferences: preferences, log: NyxLog(.websocket))
  }

  init(preferences: SecurePreferences, log: NyxLog) {
    self.preferences = preferences
    self.log = log
  }

  public var isSuperseded: Bool {
    loadIfNeeded()
    return state.value
  }

  public var isSupersededInMemory: Bool { state.value }

  public func observeIsSuperseded() -> AsyncStream<Bool> {
    loadIfNeeded()
    return state.observe()
  }

  /// Sets the flag in memory, then stores it. A refused write is logged by the error's type; the
  /// flag stays set for this process.
  public func markSuperseded() {
    state.value = true
    loaded.withLock { $0 = true }
    do {
      try preferences.saveLong(Self.key, 1)
    } catch {
      log.error("The superseded flag could not be stored (\(errorTypeName(error)))")
    }
  }

  /// Forgets the flag in memory after the erase of the phone deleted the stored one: the next
  /// access reads the store again, so a flag the erase could not delete still reads true. The
  /// in-process erase needs this where Android restarts the process.
  public func reset() {
    state.value = false
    loaded.withLock { $0 = false }
  }

  /// Reads the stored flag until one read succeeds.
  private func loadIfNeeded() {
    loaded.withLock { done in
      if done { return }
      do {
        if try preferences.getLong(Self.key, defaultValue: 0) > 0 { state.value = true }
        done = true
      } catch {
        log.warning("The superseded flag could not be read (\(errorTypeName(error)))")
      }
    }
  }
}
