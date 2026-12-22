import Foundation
import NyxDomain
import Testing

/// The rest of nyx-android's `KeyGateUseTest`, a ratchet over the app's sources with their
/// comments blanked (`SourceScan`); its NyxNavia part is `NaviaKeyGateUseTests`. The session, the
/// key vault's PIN setup and the duress erase open or close the key gate (the erase only ever
/// closes it), the gate's two getters check the two sites, the database's open and Navia's open
/// are the only readers of a key, Navia's open checks the gate once, and only the gate, the
/// session, the vault, the duress erase, the key sites and the socket name it.
/// The push path names it nowhere, since the device push key needs no gate.
///
/// Android's `SessionOpenHelper` is the database's reader there; here the database reads through
/// the `DatabasePassphraseProvider` it is handed (`NyxDatabase`), and the session container's
/// adapter (`SessionDatabaseLock`) names no gate.
struct KeyGateUseTests {
  static let session = "Packages/NyxLogic/Sources/NyxDomain/Auth/AuthenticationStateManager.swift"
  static let gate = "Packages/NyxLogic/Sources/NyxDomain/Auth/KeyGate.swift"
  static let vault = "Packages/NyxKit/Sources/NyxSecurity/Keys/KeyVault.swift"
  static let database = "Packages/NyxKit/Sources/NyxPersistence/Database/NyxDatabase.swift"
  static let biometricVault =
    "Packages/NyxKit/Sources/NyxSecurity/Biometrics/BiometricVaultImpl.swift"
  static let navia = "Packages/NyxKit/Sources/NyxNavia/NaviaManager.swift"
  static let duressErase = "Packages/NyxLogic/Sources/NyxDomain/Security/DuressWipe.swift"
  /// The ratchet's pickle key is derived from the database passphrase, and the engine is refused
  /// while the gate is closed.
  static let ratchetKey = "Packages/NyxKit/Sources/NyxNavia/RatchetCrypto.swift"

  /// The one explicit check outside the gate: Navia's open, before it constructs the native
  /// interface.
  static let keySites = [navia: "naviaOpen"]

  /// Every main file whose code names the gate: itself, its error, the session, the vault that
  /// loads it and its biometric half, the duress erase that closes it, Navia's open, the ratchet's pickle key, the socket, which reads the refusal count to
  /// warn about a message its handlers left incomplete and hands Navia's open the gate, and the
  /// composition root. The database names none: it reads through the `DatabasePassphraseProvider`
  /// it is handed, which the gate implements.
  static let naming: Set<String> = [
    gate, session, vault, duressErase,
    "Packages/NyxLogic/Sources/NyxDomain/Auth/KeyGateClosedError.swift",
    biometricVault, navia, ratchetKey,
    "Packages/NyxKit/Sources/NyxNetwork/WebSocket/WebSocketManager.swift",
    "Packages/NyxKit/Sources/NyxNetwork/WebSocket/NaviaManager+MediatorPorts.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer.swift",
  ]

  @Test("only the session and the vault's PIN setup open the key gate")
  func onlyTheSessionAndTheVaultOpen() throws {
    let opening = try SourceScan.files(matching: /\b[kK]eyGate\.open\(\)/)
    #expect(opening == [Self.session, Self.vault])
  }

  @Test("only the session, the vault, the duress erase and the biometric unlock close the key gate")
  func onlyTheseClose() throws {
    // The biometric unlock closes the gate it just loaded when the presence check wins
    let closing = try SourceScan.files(matching: /\b[kK]eyGate\.close\(\)/)
    #expect(closing == [Self.session, Self.vault, Self.duressErase, Self.biometricVault])
  }

  @Test("the key gate's two getters check the two sites, and nothing else reads a key")
  func gettersCheckTheSites() throws {
    let code = try #require(try SourceScan.code(of: Self.gate))
    let sites = Set(code.matches(of: /\bread\(\.(\w+)\)/).map { String($0.output.1) })
    #expect(sites == ["databasePassphrase", "naviaOpen"])
    #expect(sites == Set(KeyGate.Site.allCases.map { "\($0)" }))

    // The vault wraps the keys the gate holds (`snapshot()`), which is no read for use. Navia's
    // open reads the seed through the gate, and the database reads the passphrase through the
    // provider the gate implements
    let reading = try SourceScan.files(matching: /\b(?:keyGate|gate)\.(?:dbPassphrase|naviaSeed)\(/)
    #expect(reading == [Self.navia, Self.ratchetKey])
    let providing = try SourceScan.files(matching: /\bpassphraseProvider\.openEncryptedDatabase\b/)
    #expect(providing == [Self.database])
  }

  @Test("the key gate is checked once at Navia's open and nowhere else outside the gate")
  func checkedOnceAtNaviasOpen() throws {
    let checking = try SourceScan.files(matching: /\.requireOpen\(/).subtracting([Self.gate])
    #expect(checking == Set(Self.keySites.keys))
    for path in Self.keySites.keys {
      let code = try #require(try SourceScan.code(of: path))
      #expect(code.matches(of: /\.requireOpen\(/).count == 1, "\(path)")
    }
  }

  @Test("each key site checks its own site")
  func eachSiteChecksItsOwn() throws {
    for (path, site) in Self.keySites {
      let code = try #require(try SourceScan.code(of: path))
      #expect(code.contains(".requireOpen(.\(site))"), "\(path)")
    }
  }

  @Test(
    "only the gate, the session, the vault, the duress erase, the key sites and the socket name the key gate"
  )
  func onlyTheseNameTheGate() throws {
    let naming = try SourceScan.files(matching: /\bKeyGate\w*\b/)
    #expect(naming.subtracting(Self.naming) == [])
    #expect(Self.naming.subtracting(naming) == [])
  }

  @Test("the push path names no key gate, since the device push key needs none")
  func pushPathNamesNoGate() throws {
    let naming = try SourceScan.files(matching: /\bKeyGate\w*\b/)
    let pushPath = naming.filter {
      $0.hasPrefix("NotificationService/") || $0.contains("/NyxPushCore/")
        || $0.contains("/NyxPush/")
    }
    #expect(pushPath == [])
    let pushSources = try SourceScan.paths().filter { $0.contains("/NyxPushCore/") }
    #expect(pushSources.count >= 5, "the scan read no push source")
  }
}

/// nyx-android's `KeyFreeEntryPointsImportsTest` (`docs/protocols/push.md`, "What a woken app
/// does"): the code a push runs before the PIN names nothing of the encrypted database, Navia, the
/// key vault or the gate. On iOS that code is the notification service extension and the push core
/// it links, whose package dependencies already leave those modules out; the scan pins the names as
/// well, and the key vault and the gate with them.
struct KeyFreeEntryPointsImportsTests {
  static var forbidden: Regex<Substring> {
    /\b(?:import\s+(?:NyxPersistence|NyxNavia|NyxSecurity|NyxData|Navia|GRDB|SQLCipher)|KeyVault|KeyGate|Argon2Kdf|NaviaManager|NyxDatabase)\b/
  }

  /// The extension and the classes its wake runs before the PIN.
  static let entryPoints = [
    "NotificationService/NotificationService.swift",
    "Packages/NyxLogic/Sources/NyxPushCore/PushWakeHandler.swift",
    "Packages/NyxLogic/Sources/NyxPushCore/DevicePushKeys.swift",
    "Packages/NyxLogic/Sources/NyxPushCore/PushStateStore.swift",
    "Packages/NyxLogic/Sources/NyxPushCore/PushKeyKeychain.swift",
  ]

  static func isKeyFree(_ path: String) -> Bool {
    path.hasPrefix("NotificationService/")
      || path.hasPrefix("Packages/NyxLogic/Sources/NyxPushCore/")
  }

  @Test("the key-free entry points name no database, Navia or key derivation")
  func keyFreeRootsNameNoKeys() throws {
    let naming = try SourceScan.files(matching: Self.forbidden).filter(Self.isKeyFree)
    #expect(naming == [])
  }

  @Test("the push entry points and what they run sit under a key-free root")
  func entryPointsUnderKeyFreeRoots() {
    for path in Self.entryPoints {
      #expect(Self.isKeyFree(path), "\(path)")
    }
  }

  @Test("the scan reads the real entry point trees")
  func scanReadsTheTrees() throws {
    for path in Self.entryPoints {
      #expect(try SourceScan.code(of: path) != nil, "\(path)")
    }
  }

  @Test("imports and references count while comments and look-alikes do not")
  func scanReadsCode() {
    #expect(SourceScan.names("import NyxNavia\n", Self.forbidden))
    #expect(SourceScan.names("let manager: NaviaManager\n", Self.forbidden))
    #expect(
      !SourceScan.names(
        "// import NyxNavia\n/* NaviaManager */\nimport NyxNaviaTypes\nlet myCryptoManagerName = 1\n",
        Self.forbidden))
  }
}

/// The part of nyx-android's `ApplicationInjectionTest` that is not Hilt's: the app lock starts
/// before the socket's liveness monitor, since both observe the process lifecycle and the lock has
/// to decide first whether a return to the foreground locks the session.
struct ApplicationInjectionTests {
  @Test("the app lock starts before the liveness monitor")
  func appLockStartsFirst() throws {
    let code = try #require(
      try SourceScan.code(of: "Packages/NyxKit/Sources/NyxAppCore/Container/ProcessStart.swift"))
    let lock = try #require(code.firstRange(of: "appLockObserver.start("))
    let monitor = try #require(code.firstRange(of: "webSocketLivenessMonitor.start()"))
    #expect(lock.lowerBound < monitor.lowerBound)
  }
}
