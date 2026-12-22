import Foundation
import NyxLogicTestSupport
import Testing

@testable import NyxPushCore

/// Pins that the notification service extension's path never reaches a session key, the
/// database or Navia (`docs/protocols/push.md`, "What a woken app does"), the iOS counterpart of nyx-android's `KeyFreeProcessStartTest`, and the port of the
/// push service's cases of its `PrePinInjectionGraphTest`, whose cases of Hilt's graph are not
/// portable:
/// - the extension target links the NyxPushCore and NyxL10n products and nothing else
///   (`Nyx.xcodeproj`), and its sources import nothing else of the app;
/// - neither module depends, directly or through another module, on NyxSecurity, NyxPersistence,
///   NyxNavia, Navia or a module built on them (the manifests of NyxLogic, NyxKit and NyxCore);
/// - the wake handler is built from the push state and the device push keys alone, and handling
///   any push only reads a key (a fake key store).
struct NSEKeyFreeTests {
  /// The modules that hold or reach the session keys, the database, Navia or the socket.
  private static let forbidden: Set<String> = [
    "NyxSecurity", "NyxPersistence", "NyxNavia", "Navia", "NaviaBindings", "NyxNetwork", "NyxData",
    "NyxAttachments", "NyxPush", "NyxAppCore",
  ]

  @Test("the extension links the NyxPushCore and NyxL10n products only")
  func linkedProducts() throws {
    let objects = try projectObjects()
    let target = try #require(
      objects.first {
        $0.name == "NyxNotificationService" && $0.body.contains("isa = PBXNativeTarget;")
      }
    )

    #expect(
      names(in: target.body, list: "packageProductDependencies") == ["NyxPushCore", "NyxL10n"])

    let phaseID = try #require(
      target.body.firstMatch(of: #/([0-9A-F]{24}) /\* Frameworks \*/,/#).map { String($0.output.1) }
    )
    let phase = try #require(objects.first { $0.id == phaseID })
    let linked = phase.body.matches(of: #/\* (\w+) in Frameworks \*/#).map { String($0.output.1) }
    #expect(linked == ["NyxPushCore", "NyxL10n"])
  }

  @Test("the extension's sources import no module of the app but NyxPushCore and NyxL10n")
  func extensionImports() throws {
    let folder = repositoryRoot.appending(path: "NotificationService")
    let sources = try FileManager.default.contentsOfDirectory(
      atPath: folder.path(percentEncoded: false)
    )
    .filter { $0.hasSuffix(".swift") }
    #expect(!sources.isEmpty)

    for source in sources {
      let text = try sourceText("NotificationService/\(source)")
      let imports = Set(
        text.matches(of: #/(?m)^\s*(?:@\w+\s+)*import\s+(\w+)/#).map { String($0.output.1) })
      #expect(
        imports.isSubset(of: ["NyxPushCore", "NyxL10n", "UserNotifications", "Foundation", "os"]),
        "\(source) imports \(imports.sorted())")
    }
  }

  @Test("the extension's path names no session key type NyxDomain holds, nor the account")
  func noSessionKeyTypes() throws {
    // NyxPushCore depends on NyxDomain, which holds the key gate, the unwrapped keys and the ports
    // of the vault, so the module graph alone does not keep them out.
    let sessionKeyTypes = [
      "KeyGate", "KeyGateClosedError", "KeyGateNoKeysError", "UnwrappedKeys", "Argon2Kdf",
      "PinProtector", "BiometricVault", "DatabaseLock", "DatabasePassphraseProvider", "SecretBytes",
      "SecurePreferences", "AccountStore", "AccountRecord",
    ]
    var paths: [String] = []
    for folder in ["Packages/NyxLogic/Sources/NyxPushCore", "NotificationService"] {
      let names = try FileManager.default.contentsOfDirectory(
        atPath: repositoryRoot.appending(path: folder).path(percentEncoded: false)
      )
      paths += names.filter { $0.hasSuffix(".swift") }.map { "\(folder)/\($0)" }
    }
    #expect(paths.count > 1)

    for path in paths {
      // The code only: comments may name the gate to say it is not reached
      let text = try sourceText(path).replacing(#/(?m)//.*$/#, with: "")
      for name in sessionKeyTypes {
        #expect(
          text.firstMatch(of: try Regex("\\b\(name)\\b")) == nil, "\(path) names \(name)")
      }
    }
  }

  @Test("NyxPushCore and NyxL10n reach no key, storage, network or Navia module")
  func moduleDependencies() throws {
    let graph = try manifestGraph()

    // The parser read the manifests: every module of the app is there, and NyxData reaches the
    // modules this test forbids, as the manifest says.
    #expect(
      Set(graph.keys).isSuperset(of: [
        "NyxFoundation", "NyxProtocol", "NyxBlobCrypto", "NyxDomain", "NyxL10n", "NyxPushCore",
        "NyxSecurity", "NyxPersistence", "NyxNavia", "NyxNetwork", "NyxData", "NyxAttachments",
        "NyxPush", "NyxAppCore",
      ]))
    #expect(closure(of: "NyxData", in: graph).isSuperset(of: ["NyxSecurity", "NyxNavia", "Navia"]))
    #expect(graph["NyxPushCore"] == ["NyxFoundation", "NyxDomain", "NyxL10n"])

    for module in ["NyxPushCore", "NyxL10n"] {
      let reached = closure(of: module, in: graph)
      #expect(reached.isDisjoint(with: Self.forbidden), "\(module) reaches \(reached.sorted())")
    }
  }

  @Test("the wake handler runs on the push state and the device push keys alone, reading keys only")
  func handlerDependencies() throws {
    let folder = TemporaryFolder()
    let keystore = InMemoryPushKeyStore()
    let key: [UInt8] = (1...32).map(UInt8.init)
    keystore.importRaw(key, at: .a)
    let store = PushStateStore(baseDirectory: folder.url)
    let handler = PushWakeHandler(store: store, keys: DevicePushKeys(store: keystore))
    let importsBefore = keystore.imports

    // Every kind of push the extension can be handed
    let chat = handler.onMessage(try wake(key: key, kinds: 0x01), onScreen: nil)
    _ = handler.onMessage(try wake(key: key, kinds: 0x04), onScreen: chat)
    _ = handler.onMessage(
      try wake(key: [UInt8](repeating: 9, count: 32), kinds: 0x01), onScreen: chat)
    _ = handler.onMessage(["v": "1", "p": "damaged"], onScreen: nil)
    _ = handler.onMessage(["v": "2"], onScreen: nil)

    // It holds the two stores and nothing else, and wrote or deleted no key
    #expect(Mirror(reflecting: handler).children.compactMap(\.label) == ["store", "keys"])
    #expect(keystore.imports == importsBefore)
    #expect(keystore.deletions.isEmpty)
  }

  // MARK: - The project

  private struct ProjectObject {
    var id: String
    var name: String
    var body: Substring
  }

  /// Every object of `project.pbxproj` that carries a name in its comment.
  private func projectObjects() throws -> [ProjectObject] {
    let project = try sourceText("Nyx.xcodeproj/project.pbxproj")
    let pattern = #/(?ms)^\t\t([0-9A-F]{24}) /\* ([^*]+?) \*/ = \{(.*?)^\t\t\};/#
    let objects = project.matches(of: pattern).map {
      ProjectObject(id: String($0.output.1), name: String($0.output.2), body: $0.output.3)
    }
    #expect(!objects.isEmpty)
    return objects
  }

  /// The names in the comments of the list `list = ( … );` of `body`.
  private func names(in body: Substring, list: String) -> [String] {
    guard
      let start = body.range(of: "\(list) = ("),
      let end = body[start.upperBound...].range(of: ");")
    else { return [] }
    return body[start.upperBound..<end.lowerBound].matches(of: #/\* (\w+) \*/#).map {
      String($0.output.1)
    }
  }

  // MARK: - The manifests

  /// Each target of the NyxLogic, NyxKit and NyxCore manifests and the modules it names as dependencies:
  /// target names, product names, and the variables the manifest names them through.
  private func manifestGraph() throws -> [String: Set<String>] {
    var graph: [String: Set<String>] = [:]
    for path in [
      "Packages/NyxLogic/Package.swift", "Packages/NyxKit/Package.swift",
      "Packages/NyxCore/Package.swift",
    ] {
      let manifest = try sourceText(path)
      var variables: [String: Set<String>] = [:]
      for match in manifest.matches(
        of: #/(?m)^let (\w+): (?:\[Target\.Dependency\]|Target\.Dependency) = (.+)$/#)
      {
        variables[String(match.output.1)] = modules(in: match.output.2, variables: [:])
      }
      for match in manifest.matches(
        of: #/\.target\(\s*name:\s*"(\w+)"\s*(?:,\s*dependencies:\s*\[([^\]]*)\])?/#)
      {
        graph[String(match.output.1)] =
          match.output.2.map { modules(in: $0, variables: variables) } ?? []
      }
    }
    return graph
  }

  /// The modules a dependency list names.
  private func modules(in list: Substring, variables: [String: Set<String>]) -> Set<String> {
    var modules: Set<String> = []
    let token = #/\.product\(name:\s*"(\w+)",\s*package:\s*"\w+"\)|"(\w+)"|\b([a-z]\w*)\b/#
    for match in list.matches(of: token) {
      if let product = match.output.1 {
        modules.insert(String(product))
      } else if let target = match.output.2 {
        modules.insert(String(target))
      } else if let variable = match.output.3, let named = variables[String(variable)] {
        modules.formUnion(named)
      }
    }
    return modules
  }

  /// Every module `module` depends on, directly or through another.
  private func closure(of module: String, in graph: [String: Set<String>]) -> Set<String> {
    var reached: Set<String> = []
    var next = Array(graph[module] ?? [])
    while let dependency = next.popLast() {
      guard reached.insert(dependency).inserted else { continue }
      next.append(contentsOf: graph[dependency] ?? [])
    }
    return reached
  }
}
