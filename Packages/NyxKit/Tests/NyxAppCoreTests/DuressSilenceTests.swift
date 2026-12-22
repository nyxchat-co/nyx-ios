import Foundation
import Testing

/// Source ratchets for the duress erase, read as text like `KeyGateUseTests`. The port of
/// nyx-android's `DuressSilenceTest`: the erase leaves no log line and no marker, makes no network
/// call of its own, and the login has no branch for it.
struct DuressSilenceTests {
  static let erase = "Packages/NyxLogic/Sources/NyxDomain/Security/DuressWipe.swift"
  static let traces = "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Backup.swift"
  static let repository = "Packages/NyxKit/Sources/NyxSecurity/Pin/SecurityRepositoryImpl.swift"
  static let presence = [
    "Packages/NyxLogic/Sources/NyxDomain/Security/PresenceCheck.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Security/PresencePolicy.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/FilePresenceStateStore.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/SystemPresenceClock.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/SystemPresenceScheduler.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/PresenceWorker.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/PresenceSessionLock.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/PresenceBackgroundHold.swift",
    // The wipe both erases run: the presence check's and a duress PIN's
    "Packages/NyxKit/Sources/NyxData/Backup/DeviceWipeImpl.swift",
  ]
  static let login = "Packages/NyxKit/Sources/FeatureLock/Login/"

  private static var logCall: Regex<Substring> {
    /\bNyxLog\b|\bLogger\b|\bos_log\(|\bNSLog\(|\bprint\(|\blog\./
  }

  private func code(_ path: String) throws -> String {
    try #require(try SourceScan.code(of: path), "\(path) is not read")
  }

  /// The code of `SystemDeviceTraces`, from its declaration to the closing brace at column 0.
  private func tracesCode() throws -> String {
    let file = try code(Self.traces)
    let start = try #require(file.range(of: "struct SystemDeviceTraces"))
    let rest = file[start.lowerBound...]
    let end = try #require(rest.range(of: "\n}\n"))
    return String(rest[..<end.upperBound])
  }

  @Test("the duress erase and the device traces write no log line")
  func writesNoLog() throws {
    #expect(!(try code(Self.erase)).contains(Self.logCall), "DuressWipe logs")
    #expect(!(try tracesCode()).contains(Self.logCall), "SystemDeviceTraces logs")
  }

  @Test(
    "the presence check, its store, clock, scheduler, worker and the wipe it runs write no log line"
  )
  func presenceWritesNoLog() throws {
    for path in Self.presence {
      #expect(!(try code(path)).contains(Self.logCall), "\(path) logs")
    }
  }

  @Test("the duress erase never logs out, removes no push registration and leaves no erased note")
  func logsNothingOut() throws {
    let erase = try code(Self.erase)

    #expect(!erase.contains(/[Ll]ogout|[Ll]ogOut/))
    #expect(!erase.contains(/PushRegistration|PushKeys|PushState/))
    #expect(!erase.contains(/ErasedNotice|WipeMarker/))
    #expect(!erase.contains(/URLSession|WebSocketManager|WebSocketTransport|Mediator|NaviaManager/))
  }

  @Test("the duress erase takes no session lock of its own")
  func takesNoSessionLock() throws {
    let erase = try code(Self.erase)

    #expect(!erase.contains(/sessionLock|AsyncLock|NSLock|Mutex/))
  }

  @Test("the login screen has no branch for the duress PIN")
  func loginHasNoDuressBranch() throws {
    let files = try SourceScan.paths().filter { $0.hasPrefix(Self.login) }
    #expect(files.count >= 2, "the login's sources are read")

    let offenders = try files.filter { try code($0).localizedCaseInsensitiveContains("duress") }
    #expect(offenders.isEmpty)
  }

  @Test("only the erase and the repository name the duress response, no screen")
  func fewKnowTheResponse() throws {
    let naming = try SourceScan.files(matching: /\bDuressResponse\b/)

    #expect(
      Set(naming) == [Self.erase, Self.repository, Self.presence[0]])
  }

  @Test("the repository reaches the response through a closure, so no PIN screen builds the erase")
  func repositoryTakesAClosure() throws {
    let repository = try code(Self.repository)

    #expect(repository.contains("duressResponse: @escaping @Sendable () -> any DuressResponse"))
  }
}
