import Foundation
import Testing

/// Pins that ViewInspector, which reads a screen's view tree in the screen tests, reaches the
/// tests alone: it is a dependency of the test targets of NyxKit that read a screen, and of no
/// target the app, the notification service extension or the share extension links. The library
/// opens a view's private storage, so it must never ship:
/// - in the NyxKit manifest only a test target lists it (`testTarget(for:dependencies:)`), never a
///   library, `NyxTestSupport` or the app's product;
/// - the manifests of NyxCore, NyxLogic and NaviaBindings do not name it, so the extensions' path
///   cannot reach it;
/// - `Nyx.xcodeproj` links and references no ViewInspector product, and no source outside the
///   tests, the app's and the extensions' included, imports it.
///
/// The manifest scan follows the top-level `let` arrays that hold the `viewInspector` variable, so
/// a target that takes ViewInspector through a shared array is read as listing it. It is a function
/// of the text, so the failing cases below hand it manifests that break the rule.
struct ViewInspectorIsolationTests {
  /// One entry of a manifest's `targets: [ … ]` array.
  struct ManifestTarget: Equatable {
    var call: String
    var name: String
    var listsViewInspector: Bool

    var isTest: Bool { call.contains("testTarget") }
  }

  /// The names through which a target of `manifest` can list ViewInspector: the `viewInspector`
  /// variable, and every top-level `let` whose value names one of these, so a dependency array
  /// shared by several targets carries it to all of them.
  static func viewInspectorNames(in manifest: String) -> Set<String> {
    let code = codeOnly(manifest)
    let declarations = topLevelLets(in: code)
    var names: Set<String> = ["viewInspector"]
    var grew = true
    while grew {
      grew = false
      for (name, value) in declarations where !names.contains(name) {
        if mentions(value, anyOf: names) {
          names.insert(name)
          grew = true
        }
      }
    }
    return names
  }

  /// The `let` declarations that start a line of `code`, by name with their value, apart from the
  /// package itself: a declaration runs to the next line that starts with a letter.
  private static func topLevelLets(in code: String) -> [(name: String, value: String)] {
    var chunks: [String] = []
    for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.first?.isLetter == true || chunks.isEmpty {
        chunks.append(String(line))
      } else {
        chunks[chunks.count - 1] += "\n" + line
      }
    }
    return chunks.compactMap { chunk in
      guard let head = chunk.firstMatch(of: #/^let\s+(\w+)[^=\n]*=(?<value>(?s:.*))$/#),
        !head.output.value.contains(#/^\s*Package\(/#)
      else { return nil }
      return (String(head.output.1), String(head.output.value))
    }
  }

  /// Whether `text` uses any of `names` as a whole word, or names the product literal.
  private static func mentions(_ text: String, anyOf names: Set<String>) -> Bool {
    text.contains(#""ViewInspector""#)
      || text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).contains {
        names.contains(String($0))
      }
  }

  /// The targets of `manifest`, with whether each names ViewInspector, as the `viewInspector`
  /// variable of the manifest, a shared array that holds it, or the product itself. Comments and
  /// strings are read as such.
  static func targets(in manifest: String) -> [ManifestTarget] {
    let code = codeOnly(manifest)
    let names = viewInspectorNames(in: manifest)
    guard let start = code.firstRange(of: #/(?m)^\s*targets:\s*\[/#) else { return [] }
    var targets: [ManifestTarget] = []
    var index = start.upperBound
    var depth = 0
    var elementStart: String.Index?
    while index < code.endIndex {
      let character = code[index]
      if character == "(" || character == "[" {
        if depth == 0, character == "(" { elementStart = elementStart ?? index }
        depth += 1
      } else if character == ")" || character == "]" {
        if depth == 0 { break }
        depth -= 1
        if depth == 0, character == ")", let from = elementStart {
          let head = headOfCall(in: code, before: from)
          let body = String(code[from...index])
          targets.append(
            ManifestTarget(
              call: head, name: targetName(in: body),
              listsViewInspector: mentions(body, anyOf: names)))
          elementStart = nil
        }
      }
      index = code.index(after: index)
    }
    return targets
  }

  /// `manifest` without comments, and with the text of each string literal kept.
  private static func codeOnly(_ manifest: String) -> String {
    manifest.replacing(#/(?m)//.*$/#, with: "")
  }

  /// The word before the `(` at `index`: `.target`, `.testTarget`, `testTarget`, …
  private static func headOfCall(in code: String, before index: String.Index) -> String {
    var start = index
    while start > code.startIndex {
      let previous = code.index(before: start)
      guard code[previous].isLetter || code[previous] == "." else { break }
      start = previous
    }
    return String(code[start..<index])
  }

  /// The target's name: `name: "X"`, or the module of `for: "X"` the helper makes `XTests` of.
  private static func targetName(in body: String) -> String {
    if let name = body.firstMatch(of: #/name:\s*"(\w+)"/#) { return String(name.output.1) }
    if let module = body.firstMatch(of: #/for:\s*"(\w+)"/#) { return "\(module.output.1)Tests" }
    return ""
  }

  /// The targets of `manifest` that list ViewInspector without being test targets.
  static func productionTargetsListingViewInspector(in manifest: String) -> [String] {
    targets(in: manifest).filter { $0.listsViewInspector && !$0.isTest }.map(\.name)
  }

  /// The paths of the sources among `files` that import ViewInspector.
  static func importing(_ files: [String: String]) -> [String] {
    files.filter {
      $0.value.firstMatch(of: #/(?m)^\s*(?:@\w+\s+)*import\s+ViewInspector\b/#) != nil
    }.keys.sorted()
  }

  // MARK: - The NyxKit manifest

  @Test("only test targets of NyxKit list ViewInspector, and several do")
  func onlyTestTargetsListIt() throws {
    let manifest = try AppSources.text("Packages/NyxKit/Package.swift")

    let linking = Self.targets(in: manifest).filter(\.listsViewInspector)

    #expect(linking.count >= 5, "\(linking.map(\.name))")
    let offenders = linking.filter { !$0.isTest }.map(\.name)
    #expect(offenders.isEmpty, "\(offenders)")
    #expect(Self.productionTargetsListingViewInspector(in: manifest).isEmpty)
    // The scan sees the manifest's targets, `NyxTestSupport` and the app's product among them
    let all = Self.targets(in: manifest)
    #expect(all.contains { $0.name == "NyxTestSupport" && !$0.listsViewInspector })
    #expect(all.contains { $0.name == "NyxAppCore" && !$0.listsViewInspector })
  }

  @Test("the shared dependency arrays of the manifest do not carry ViewInspector")
  func sharedArraysDoNotCarryIt() throws {
    let manifest = try AppSources.text("Packages/NyxKit/Package.swift")

    let names = Self.viewInspectorNames(in: manifest)

    #expect(names == ["viewInspector"], "\(names.sorted())")
    // The scan reads the arrays the feature targets are made from
    let features = Self.targets(in: manifest).filter { $0.name.hasPrefix("Feature") && !$0.isTest }
    #expect(features.count >= 10, "\(features.map(\.name))")
    #expect(features.allSatisfy { !$0.listsViewInspector }, "\(features.map(\.name))")
  }

  @Test("the manifest names ViewInspector as a package, and in no product")
  func packageDependencyOnly() throws {
    let manifest = try AppSources.text("Packages/NyxKit/Package.swift")
    let code = manifest.replacing(#/(?m)//.*$/#, with: "")

    let products = try #require(code.firstMatch(of: #/(?s)products:\s*\[(.*?)\],\s*dependencies:/#))
    #expect(!products.output.1.contains("ViewInspector"))
    #expect(code.contains(#".package(path: "../Vendor/ViewInspector")"#))
  }

  @Test("no other manifest of the app's packages names ViewInspector")
  func otherManifestsDoNotName() throws {
    for path in [
      "Packages/NyxCore/Package.swift", "Packages/NyxLogic/Package.swift",
      "Packages/NaviaBindings/Package.swift",
    ] {
      let manifest = try AppSources.text(path)
      #expect(!manifest.contains("ViewInspector"), "\(path)")
    }
  }

  // MARK: - The project and the sources

  @Test("the app and its extensions link no ViewInspector product")
  func projectLinksNone() throws {
    let project = try AppSources.text("Nyx.xcodeproj/project.pbxproj")

    #expect(project.contains("NyxAppCore"), "the scan reads the project")
    #expect(!project.contains("ViewInspector"))
  }

  @Test("no source of the app, the extensions or a library module imports ViewInspector")
  func noProductionSourceImportsIt() throws {
    var files: [String: String] = [:]
    for directory in [
      "App", "NotificationService", "ShareExtension", "Packages/NyxKit/Sources",
      "Packages/NyxLogic/Sources", "Packages/NyxCore/Sources", "Packages/NyxKit/Tests/Support",
      "Packages/NyxLogic/Tests/Support",
    ] {
      files.merge(try AppSources.swiftFiles(in: directory)) { first, _ in first }
    }

    #expect(files.count > 200, "the scan reads the sources: \(files.count)")
    #expect(Self.importing(files).isEmpty, "\(Self.importing(files))")
  }

  // MARK: - The scan fails what it should

  private static let linked = """
    let viewInspector: Target.Dependency = .product(name: "ViewInspector", package: "ViewInspector")
    let package = Package(
      name: "Kit",
      products: [.library(name: "Kit", targets: ["Kit"])],
      dependencies: [.package(path: "../Vendor/ViewInspector")],
      targets: [
        .target(name: "Kit", dependencies: ["Other"]),
        // .target(name: "Commented", dependencies: [viewInspector]),
        testTarget(for: "Kit", dependencies: [viewInspector]),
        .testTarget(name: "OtherTests", dependencies: ["Kit", .product(name: "ViewInspector", package: "ViewInspector")]),
      ]
    )
    """

  @Test("the scan lets test targets list it, helper or not, and reads a comment as a comment")
  func scanAcceptsTestTargets() {
    let targets = Self.targets(in: Self.linked)

    #expect(targets.map(\.name) == ["Kit", "KitTests", "OtherTests"])
    #expect(targets.map(\.listsViewInspector) == [false, true, true])
    #expect(targets.map(\.isTest) == [false, true, true])
    #expect(Self.productionTargetsListingViewInspector(in: Self.linked).isEmpty)
  }

  @Test("the scan names a library that lists it by the variable, and one that lists the product")
  func scanFailsALibrary() {
    let byVariable = Self.linked.replacing(
      #"dependencies: ["Other"]"#, with: "dependencies: [\"Other\", viewInspector]")
    let byProduct = Self.linked.replacing(
      #"dependencies: ["Other"]"#,
      with: #"dependencies: [.product(name: "ViewInspector", package: "ViewInspector")]"#)

    #expect(Self.productionTargetsListingViewInspector(in: byVariable) == ["Kit"])
    #expect(Self.productionTargetsListingViewInspector(in: byProduct) == ["Kit"])
  }

  private static let shared = """
    let viewInspector: Target.Dependency = .product(name: "ViewInspector", package: "ViewInspector")
    let unrelated: [Target.Dependency] = ["Domain"]
    let screenTests: [Target.Dependency] = ["Domain", viewInspector]
    let everyone: [Target.Dependency] = screenTests + ["Design"]
    let package = Package(
      name: "Kit",
      targets: [
        .target(name: "Kit", dependencies: unrelated),
        .target(name: "Feature", dependencies: everyone + ["Other"]),
        testTarget(for: "Kit", dependencies: screenTests),
      ]
    )
    """

  @Test("the scan follows a shared array that holds it, to the library and the test target alike")
  func scanFollowsASharedArray() {
    let targets = Self.targets(in: Self.shared)

    #expect(
      Self.viewInspectorNames(in: Self.shared) == ["viewInspector", "screenTests", "everyone"])
    #expect(targets.map(\.name) == ["Kit", "Feature", "KitTests"])
    #expect(targets.map(\.listsViewInspector) == [false, true, true])
    #expect(Self.productionTargetsListingViewInspector(in: Self.shared) == ["Feature"])
  }

  @Test("the scan names the shared test support, a plain target, when it lists it")
  func scanFailsTheTestSupport() {
    let manifest = """
      let package = Package(
        name: "Kit",
        targets: [
          .target(
            name: "NyxTestSupport",
            dependencies: ["NyxDomain", viewInspector],
            path: "Tests/Support"
          ),
          .executableTarget(name: "Tool", dependencies: [viewInspector]),
        ]
      )
      """

    #expect(
      Self.productionTargetsListingViewInspector(in: manifest) == ["NyxTestSupport", "Tool"])
  }

  @Test("the import scan names a file that imports it, with an attribute or not")
  func importScanFails() {
    let files = [
      "A.swift": "import SwiftUI\nimport ViewInspector\n",
      "B.swift": "@testable import ViewInspector\n",
      "C.swift": "import SwiftUI\n// import ViewInspector\nlet viewInspectorLike = 1\n",
    ]

    #expect(Self.importing(files) == ["A.swift", "B.swift"])
  }
}

extension AppSources {
  /// The text of the file at `path`, relative to the repository.
  static func text(_ path: String) throws -> String {
    try String(contentsOf: repositoryRoot.appending(path: path), encoding: .utf8)
  }

  /// The Swift sources under `directory`, relative to the repository, by their path.
  static func swiftFiles(in directory: String) throws -> [String: String] {
    let root = repositoryRoot.appending(path: directory, directoryHint: .isDirectory)
    guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    else { return [:] }
    var sources: [String: String] = [:]
    for case let url as URL in files where url.pathExtension == "swift" {
      let relative = url.path(percentEncoded: false)
        .replacingOccurrences(of: repositoryRoot.path(percentEncoded: false), with: "")
      sources[relative] = try String(contentsOf: url, encoding: .utf8)
    }
    return sources
  }
}
