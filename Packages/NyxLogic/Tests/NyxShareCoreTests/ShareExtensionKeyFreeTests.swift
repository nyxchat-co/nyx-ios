import Foundation
import Testing

@testable import NyxShareCore

/// Pins that the share extension never reaches a session key, the database or Navia, the share
/// counterpart of `NSEKeyFreeTests` (design: the extension links NyxShareCore and NyxL10n and
/// nothing else, and holds the app group alone):
/// - the extension target links the NyxShareCore and NyxL10n products only (`Nyx.xcodeproj`), and
///   its sources import nothing else of the app;
/// - NyxShareCore depends on NyxFoundation and NyxL10n only, so nothing it reaches holds a key,
///   a row or a socket;
/// - the extension's entitlements are the app group and nothing else, and its `Info.plist` is the
///   share point with an activation rule that counts: never `TRUEPREDICATE`, never a clause the
///   composer cannot take.
///
/// Also pins what the extension must not turn the app into: no document types and no URL scheme.
struct ShareExtensionKeyFreeTests {
  /// The modules that hold or reach the session keys, the database, Navia or the socket.
  private static let forbidden: Set<String> = [
    "NyxSecurity", "NyxPersistence", "NyxNavia", "Navia", "NaviaBindings", "NyxNetwork", "NyxData",
    "NyxAttachments", "NyxPush", "NyxPushCore", "NyxAppCore", "NyxDomain", "NyxProtocol",
    "NyxBlobCrypto",
  ]

  @Test("the extension links the NyxShareCore and NyxL10n products only")
  func linkedProducts() throws {
    let objects = try projectObjects()
    let target = try #require(
      objects.first {
        $0.name == "NyxShareExtension" && $0.body.contains("isa = PBXNativeTarget;")
      }
    )

    #expect(
      names(in: target.body, list: "packageProductDependencies") == ["NyxShareCore", "NyxL10n"])

    let phaseID = try #require(
      target.body.firstMatch(of: #/([0-9A-F]{24}) /\* Frameworks \*/,/#).map { String($0.output.1) }
    )
    let phase = try #require(objects.first { $0.id == phaseID })
    let linked = phase.body.matches(of: #/\* (\w+) in Frameworks \*/#).map { String($0.output.1) }
    #expect(linked == ["NyxShareCore", "NyxL10n"])
  }

  @Test("the extension's sources import no module of the app but NyxShareCore and NyxL10n")
  func extensionImports() throws {
    let folder = repositoryRoot.appending(path: "ShareExtension")
    let sources = try FileManager.default.contentsOfDirectory(
      atPath: folder.path(percentEncoded: false)
    )
    .filter { $0.hasSuffix(".swift") }
    #expect(!sources.isEmpty)

    for source in sources {
      let text = try sourceText("ShareExtension/\(source)")
      let imports = Set(
        text.matches(of: #/(?m)^\s*(?:@\w+\s+)*import\s+(\w+)/#).map { String($0.output.1) })
      #expect(
        imports.isSubset(of: [
          "NyxShareCore", "NyxL10n", "UIKit", "UniformTypeIdentifiers", "Foundation", "os",
        ]),
        "\(source) imports \(imports.sorted())")
    }
  }

  @Test("the extension's path names no session key type")
  func noSessionKeyTypes() throws {
    let sessionKeyTypes = [
      "KeyGate", "UnwrappedKeys", "Argon2Kdf", "PinProtector", "BiometricVault", "DatabaseLock",
      "DatabasePassphraseProvider", "SecretBytes", "SecurePreferences", "KeyVault",
      "AccountStore", "AccountRecord",
    ]
    var paths: [String] = []
    for folder in ["Packages/NyxLogic/Sources/NyxShareCore", "ShareExtension"] {
      let names = try FileManager.default.contentsOfDirectory(
        atPath: repositoryRoot.appending(path: folder).path(percentEncoded: false)
      )
      paths += names.filter { $0.hasSuffix(".swift") }.map { "\(folder)/\($0)" }
    }
    #expect(paths.count > 2)

    for path in paths {
      let text = try sourceText(path).replacing(#/(?m)//.*$/#, with: "")
      for name in sessionKeyTypes {
        #expect(text.firstMatch(of: try Regex("\\b\(name)\\b")) == nil, "\(path) names \(name)")
      }
    }
  }

  @Test("NyxShareCore depends on NyxFoundation and NyxL10n only, and reaches no key or storage")
  func moduleDependencies() throws {
    let graph = try manifestGraph()

    #expect(
      Set(graph.keys).isSuperset(of: ["NyxFoundation", "NyxL10n", "NyxShareCore", "NyxData"]))
    #expect(graph["NyxShareCore"] == ["NyxFoundation", "NyxL10n"])
    for module in ["NyxShareCore", "NyxL10n"] {
      let reached = closure(of: module, in: graph)
      #expect(reached.isDisjoint(with: Self.forbidden), "\(module) reaches \(reached.sorted())")
    }
  }

  // MARK: - The bundle

  @Test("the extension is a share extension, with the app group alone")
  func extensionPoint() throws {
    let info = try propertyList("ShareExtension/Info.plist")
    let extensionKeys = try #require(info["NSExtension"] as? [String: Any])

    #expect(extensionKeys["NSExtensionPointIdentifier"] as? String == "com.apple.share-services")
    #expect(
      extensionKeys["NSExtensionPrincipalClass"] as? String
        == "$(PRODUCT_MODULE_NAME).ShareViewController")
    #expect(info["NyxSharedKeychainAccessGroup"] == nil)
  }

  @Test("the share sheet labels the extension with the app's own name")
  func sharesTheAppsName() throws {
    let info = try propertyList("ShareExtension/Info.plist")
    let app = try propertyList("App/Info.plist")

    let name = try #require(app["CFBundleDisplayName"] as? String)
    #expect(info["CFBundleDisplayName"] as? String == name)
  }

  @Test("Done waits for the copy: finishing the request ends the process mid-copy")
  func doneWaitsForTheCopy() throws {
    let text = try sourceText("ShareExtension/ShareViewController.swift")
      .replacing(#/(?m)//.*$/#, with: "")

    #expect(text.contains("doneButton.isEnabled = false"))
    #expect(text.contains("doneButton.isEnabled = true"))
    #expect(
      text.ranges(of: "doneButton.isEnabled = true").count == 1
        && text.firstRange(of: "func show(")!.lowerBound
          < text.firstRange(of: "doneButton.isEnabled = true")!.lowerBound
    )
  }

  @Test("the extension blanks its view while it is not active, for the app switcher's snapshot")
  func coversItselfWhenNotActive() throws {
    let text = try sourceText("ShareExtension/ShareViewController.swift")
      .replacing(#/(?m)//.*$/#, with: "")

    #expect(text.contains("NSExtensionHostWillResignActive"))
    #expect(text.contains("NSExtensionHostDidBecomeActive"))
    #expect(!text.contains("UIApplication.") && !text.contains("UIScene."))
    #expect(text.contains("cover.isHidden = false") && text.contains("cover.isHidden = true"))
  }

  @Test("the activation rule is a dictionary that counts, never TRUEPREDICATE")
  func activationRule() throws {
    let info = try propertyList("ShareExtension/Info.plist")
    let attributes = try #require(
      (info["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any])
    let rule = try #require(
      attributes["NSExtensionActivationRule"] as? [String: Any],
      "a string rule, TRUEPREDICATE above all, is refused at review and takes every share")

    let cap = ShareLimits.maxItems
    #expect(rule["NSExtensionActivationSupportsImageWithMaxCount"] as? Int == cap)
    #expect(rule["NSExtensionActivationSupportsMovieWithMaxCount"] as? Int == cap)
    #expect(rule["NSExtensionActivationSupportsFileWithMaxCount"] as? Int == cap)
    #expect(rule["NSExtensionActivationSupportsText"] as? Bool == true)
    #expect(rule["NSExtensionActivationSupportsWebURLWithMaxCount"] as? Int == 1)
    #expect(rule.count == 5, "\(rule.keys.sorted())")
  }

  @Test("the app opens no documents and has no URL scheme: the extension is the one way in")
  func appTakesNothingElse() throws {
    let info = try propertyList("App/Info.plist")

    #expect(info["CFBundleDocumentTypes"] == nil)
    #expect(info["CFBundleURLTypes"] == nil)
    #expect(info["UISupportsDocumentBrowser"] == nil)
    #expect(info["LSSupportsOpeningDocumentsInPlace"] == nil)
  }

  @Test("the app embeds the share extension and builds it first")
  func appEmbedsTheExtension() throws {
    let objects = try projectObjects()
    let embed = try #require(
      objects.first { $0.name == "Embed Foundation Extensions" })

    let embedded = embed.body.matches(of: #/\* (\w+)\.appex in Embed/#).map { String($0.output.1) }
    #expect(embedded == ["NyxNotificationService", "NyxShareExtension"])
    // The app target depends on it, so it is built first
    #expect(
      objects.contains {
        $0.name == "PBXTargetDependency" && $0.body.contains("/* NyxShareExtension */;")
      })
    let target = try #require(
      objects.first {
        $0.name == "NyxShareExtension" && $0.body.contains("isa = PBXNativeTarget;")
      })
    #expect(target.body.contains("productType = \"com.apple.product-type.app-extension\";"))
    // The bundle id is the app's, with the extension's name
    let configurations = objects.filter { $0.body.contains("ShareExtension/Info.plist") }
    #expect(!configurations.isEmpty)
    for configuration in configurations {
      #expect(
        configuration.body.contains("PRODUCT_BUNDLE_IDENTIFIER = com.nyx.nyxchat.ShareExtension;"))
    }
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

  /// Each target of the NyxLogic, NyxKit and NyxCore manifests and the modules it names as
  /// dependencies.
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
