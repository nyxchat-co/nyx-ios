import NyxDomain
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// `RoutedLinkPreviewSource`: nyx-android's `RoutedLinkPreviewSourceTest`.
@Suite(.timeLimit(.minutes(1)))
struct RoutedLinkPreviewSourceTests {
  private final class CountingSource: LinkPreviewSource {
    private let asked = OSAllocatedUnfairLock(initialState: 0)
    var count: Int { asked.withLock { $0 } }

    func fetch(_ url: String) async throws -> LinkPreview? {
      asked.withLock { $0 += 1 }
      return LinkPreview(url: url, title: "T")
    }
  }

  @Test("should answer with no preview while Tor is on, and the fetcher's when it is turned off")
  func followsTheRoute() async throws {
    let route = MediatorRouteStore.chosen()
    let fetcher = CountingSource()
    let source = RoutedLinkPreviewSource(fetcher: fetcher, route: route)

    route.setLevel(.tor)
    #expect(try await source.fetch("https://example.org/a") == nil)
    #expect(fetcher.count == 0)

    route.setLevel(.standard)
    #expect(try await source.fetch("https://example.org/a")?.title == "T")
    #expect(fetcher.count == 1)
  }
}
