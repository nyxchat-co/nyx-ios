import Foundation
import NyxNetwork
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// How the app carries "Use Tor for all chats": every clearnet session of the container asks
/// the one route store, a device wipe puts the route back, and the main account's route stays walled
/// off from the whistles' and the directory's. nyx-android's `MainRouteIsolationTest`, and the
/// wiring its Hilt modules have no tests for.
@MainActor
struct MainRouteWiringTests {
  private static let sources = AppSources.repositoryRoot.appending(
    path: "Packages/NyxKit/Sources", directoryHint: .isDirectory)

  /// The Swift files under `directory` of NyxKit's sources, by their path below it, and their text.
  private static func read(_ directory: String = "") throws -> [String: String] {
    let root = sources.appending(path: directory, directoryHint: .isDirectory)
    let files = try #require(
      FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var found: [String: String] = [:]
    for case let url as URL in files where url.pathExtension == "swift" {
      let path = url.path(percentEncoded: false).replacingOccurrences(
        of: sources.path(percentEncoded: false), with: "")
      found[path] = try String(contentsOf: url, encoding: .utf8)
    }
    return found
  }

  @Test("every clearnet session the container hands out stops while the route is Tor")
  func sessionsFollowTheStore() async throws {
    let container = try ContainerHarness().container
    let url = try #require(URL(string: "wss://mediator.example/ws"))
    container.mediatorRouteStore.setLevel(.tor)

    var events = container.pinnedSession.connect(to: url).events.makeAsyncIterator()

    #expect(await events.next() == .failed(reason: "All chats go through Tor"))
    #expect(container.clearnetGate.isClosed)
    #expect(try await container.linkPreviewSource.fetch("https://example.org/") == nil)
  }

  @Test("the main account's isolation keys are named in one file only")
  func keysInOneFile() throws {
    let named = try Self.read().filter {
      $0.value.contains("nyx-main-socket") || $0.value.contains("nyx-main-blob")
    }

    #expect(Set(named.keys) == ["NyxTor/MainOnionRoute.swift"])
  }

  @Test("the whistle and directory code never name the main account's route")
  func whistlesStayApart() throws {
    let forbidden =
      /\b(MainOnionRoute|MediatorRouteStore|MediatorRouteController|OnionMediatorDialer|ClearnetGate)\b/
    var found: [String] = []
    for directory in ["NyxWhistle", "NyxAttachments/Directory"] {
      for (path, source) in try Self.read(directory)
      where !path.contains("/MainRoute/") && source.contains(forbidden) {
        found.append(path)
      }
    }

    #expect(found.isEmpty, "\(found)")
  }

  @Test("every place that builds a URLSession is a Tor one or carries the gate")
  func everySessionIsGated() throws {
    let builders = try Self.read().filter { $0.value.contains("URLSession(") }

    #expect(
      Set(builders.keys) == [
        "NyxAttachments/HTTP/BlobHttpClientFactory.swift",
        "NyxNetwork/Transport/PinnedSession.swift",
        "NyxTor/TorHttp.swift",
      ])
    #expect(
      try #require(builders["NyxAttachments/HTTP/BlobHttpClientFactory.swift"]).contains(
        "try gate.check()"))
    #expect(
      try #require(builders["NyxNetwork/Transport/PinnedSession.swift"]).contains("gate.isClosed"))
  }

  @Test("no source reaches the network outside a listed file")
  func noSourceReachesTheNetworkOutsideAListedFile() throws {
    let surfaces = ["AsyncImage(", "URLSession.shared", "NWConnection("]
    let found = try Self.read().filter { path, source in
      !path.hasPrefix("NyxDeviceTransfer/")
        && path != "NyxData/LinkPreview/NetworkLinkTransport.swift"
        && surfaces.contains { source.contains($0) }
    }

    #expect(found.isEmpty, "\(found.keys.sorted())")
  }

  @Test(
    "only the route controller changes the stored route, so only a confirmed action turns it off")
  func onlyTheControllerChangesTheRoute() throws {
    let callers = try Self.read().filter {
      $0.key != "NyxNetwork/Route/MediatorRouteStore.swift"
        && $0.value.contains(
          /\bstore\.setLevel\(|\broute\.setLevel\(|\brouteStore\.setLevel\(/)
    }

    #expect(Set(callers.keys) == ["NyxWhistle/MainRoute/MediatorRouteController.swift"])
  }
}
