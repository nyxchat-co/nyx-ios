import Foundation
import NyxDomain
import Testing

@testable import NyxNavia

/// The wall between a whistle account and the main socket, held by types and by the sources
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): a frame packed
/// from a whistle account is a `WhistlePacked`, which no send function of the main socket accepts;
/// only the Navia choke point that makes it and the whistle link name that type; and the whistle
/// module reaches neither the main socket, its advertise writer, its control client, its control
/// outbox, its push registration nor the app's shared HTTP session. Whatever the guard in
/// `NaviaManager` does at run time, this is the compile-time half. Mirrors nyx-android's
/// `WhistleIsolationTest`.
@Suite
struct WhistleIsolationTests {
  static let packages: URL = {
    URL(filePath: #filePath)
      .deletingLastPathComponent()  // NyxWhistleTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // NyxKit
  }()

  /// The Swift sources under `Sources/<module>`, by path below `Sources`.
  static func sources(of module: String) throws -> [String: String] {
    let root = packages.appending(path: "Sources/\(module)", directoryHint: .isDirectory)
    let files = try #require(
      FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var result: [String: String] = [:]
    for case let url as URL in files where url.pathExtension == "swift" {
      let path = String(
        url.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count)
      ).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      result["\(module)/\(path)"] = try String(contentsOf: url, encoding: .utf8)
    }
    return result
  }

  static func allSources() throws -> [String: String] {
    let root = packages.appending(path: "Sources", directoryHint: .isDirectory)
    let modules = try FileManager.default.contentsOfDirectory(
      atPath: root.path(percentEncoded: false))
    var result: [String: String] = [:]
    for module in modules.sorted() { result.merge(try sources(of: module)) { first, _ in first } }
    return result
  }

  @Test("a whistle frame is no routed frame, so no send of the main socket takes one")
  func whistleFrameIsNoRoutedFrame() {
    // Distinct types: a function that takes a `RoutedFrame` cannot be handed this one
    #expect(WhistlePacked.self != RoutedFrame.self)
    let packed = WhistlePacked(whistleDid: "did:peer:2.w", text: "secret frame", ackId: "id")
    #expect(!String(describing: packed).contains("secret frame"))
    #expect(!String(reflecting: packed).contains("secret frame"))
  }

  @Test("only Navia's whistle packs and the whistle link name a whistle frame")
  func onlyTheChokePointNamesAWhistleFrame() throws {
    let named = try Self.allSources().filter { $0.value.contains("WhistlePacked") }.keys.sorted()

    #expect(
      named == [
        "NyxNavia/NaviaManager+Mailbox.swift", "NyxNavia/NaviaManager+Whistle.swift",
        "NyxNavia/WhistlePacked.swift", "NyxWhistle/WhistleLink.swift",
      ])
  }

  @Test("Navia hands out a link frame from its whistle and mailbox packs only")
  func fourProducers() throws {
    let navia = try Self.sources(of: "NyxNavia")
    let producers = navia.values.flatMap { source in
      source.matches(of: #/func (\w+)\([^)]*\)[^{]*-> WhistlePacked/#).map { String($0.output.1) }
    }

    #expect(
      Set(producers) == [
        "packWhistleRouted", "packWhistleRoutedIfOpen", "packWhistleDirect",
        "packWhistleDirectIfOpen", "packMailboxRouted", "packMailboxRoutedIfOpen",
        "packMailboxDirect", "packMailboxDirectIfOpen", "packMailboxRotation",
      ])
  }

  @Test(
    "the whistle module reaches neither the main socket, its writers, nor the shared HTTP session")
  func whistleModuleReachesNothingOfTheMainAccount() throws {
    let forbidden =
      #/\b(WebSocketRepository|WebSocketManager|MediatorAuthAdvertiser|MediatorControlClient|ControlClient|PushRegistrar|ControlOutbox\w*|FlushControlOutbox\w*|MediatorDidRepository|NetworkConfig|BlobHttpClientFactory|URLSession\.shared|URLSessionConfiguration)\b/#

    let found = try Self.sources(of: "NyxWhistle").flatMap { path, source in
      Self.code(of: source).matches(of: forbidden).map { "\(path): \($0.output.0)" }
    }

    #expect(found.isEmpty, "The whistle module names the main account's network: \(found)")
  }

  @Test(
    "the whistle module opens URLSession tasks from Tor's sessions and makes no session of its own")
  func noSessionOfItsOwn() throws {
    let sources = try Self.sources(of: "NyxWhistle")
    let makers = sources.filter { $0.value.contains("URLSession(") }.keys

    #expect(makers.isEmpty, "\(Array(makers))")
    let torUsers = sources.filter { $0.value.contains("torHttp.session(for:") }.keys.sorted()
    #expect(
      torUsers == [
        "NyxWhistle/TorDirectoryTransport.swift", "NyxWhistle/TorWhistleBlobLanes.swift",
        "NyxWhistle/TorWhistleSocketFactory.swift",
      ])
  }

  @Test(
    "the directory and the logos reach the mediator through the transport, on no session of the app"
  )
  func directoryOverTorOnly() throws {
    let session = #/\b(PinnedSession|URLSession\.shared|URLSessionConfiguration|URLSession\()/#
    let sources = try Self.allSources().filter {
      $0.key.hasPrefix("NyxData/Directory/") || $0.key.hasPrefix("NyxAttachments/Directory/")
    }

    let found = sources.flatMap { path, source in
      Self.code(of: source).matches(of: session).map { "\(path): \($0.output.0)" }
    }

    #expect(!sources.isEmpty)
    #expect(found.isEmpty, "The directory names a session of the app: \(found)")
  }

  @Test("no class of the clearnet whistle transport is left")
  func noClearnetLeftovers() throws {
    let leftovers =
      #/\b(ResendUnconfirmedWhistleOpensUseCase|liveReceiveDids|resendUnconfirmedOpens|unconfirmedOpens|ReceiveDidSource\.whistle|DidClass\.whistle)\b/#

    let found = try Self.allSources().flatMap { path, source in
      source.matches(of: leftovers).map { "\(path): \($0.output.0)" }
    }

    #expect(found.isEmpty, "The old whistle transport is still named: \(found)")
  }

  @Test("the data layer and the extensions' modules do not depend on Tor or the whistle links")
  func moduleGraph() throws {
    let manifest = try String(
      contentsOf: Self.packages.appending(path: "Package.swift"), encoding: .utf8)
    for module in ["NyxNetwork", "NyxData", "NyxPush", "NyxNavia"] {
      let target = try #require(Self.targetBlock(module, in: manifest), "\(module)")
      #expect(!target.contains("\"NyxTor\""), "\(module)")
      #expect(!target.contains("\"NyxWhistle\""), "\(module)")
    }
    let dependents = Self.targetNames(in: manifest).filter { name in
      !name.hasSuffix("Tests") && name != "NyxWhistle"
        && (Self.targetBlock(name, in: manifest)?.contains("\"NyxWhistle\"") ?? false)
    }
    #expect(dependents == ["NyxAppCore"])
  }

  /// `source` without its comment lines, which may name what the code must not.
  static func code(of source: String) -> String {
    source.split(separator: "\n", omittingEmptySubsequences: false)
      .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
      .joined(separator: "\n")
  }

  /// The text of the `.target(name: "<module>" ...)` call, up to the next target.
  static func targetBlock(_ module: String, in manifest: String) -> String? {
    guard
      let start = manifest.range(
        of: "\\.target\\(\\s*name: \"\(module)\"", options: .regularExpression)
    else { return nil }
    let rest = manifest[start.upperBound...]
    let ends = [
      "\n    .target(", "\n    testTarget(", "\n    .testTarget(", "\n    .binaryTarget(",
    ]
    .compactMap { rest.range(of: $0)?.lowerBound }
    return String(rest[..<(ends.min() ?? rest.endIndex)])
  }

  static func targetNames(in manifest: String) -> [String] {
    manifest.matches(of: #/\.target\(\s*name: "(\w+)"/#).map { String($0.output.1) }
  }
}
