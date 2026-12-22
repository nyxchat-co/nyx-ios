import Foundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `BuildLinkPreviewUseCase`: nyx-android's `BuildLinkPreviewUseCaseTest`, then the gate that fails
/// closed.
@Suite(.timeLimit(.minutes(1)))
struct BuildLinkPreviewUseCaseTests {
  private let url = "https://example.org/a"
  private let network = FakeNetworkConnectivityRepository()

  private struct Failure: Error {}

  private final class Setting: LinkPreviewSettingRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<Bool, any Error>
    private(set) var reads = 0

    init(_ answer: Result<Bool, any Error>) { self.answer = answer }

    func isEnabled() throws -> Bool {
      try lock.withLock {
        reads += 1
        return try answer.get()
      }
    }

    func setEnabled(_ enabled: Bool) throws { lock.withLock { answer = .success(enabled) } }
  }

  private final class Source: LinkPreviewSource, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    let preview: LinkPreview?

    init(_ preview: LinkPreview? = nil) { self.preview = preview }

    var fetched: [String] { lock.withLock { urls } }

    func fetch(_ url: String) async throws -> LinkPreview? {
      lock.withLock { urls.append(url) }
      return preview
    }
  }

  @Test("fetches nothing in a whistle thread, setting on or off")
  func fetchesNothingInAWhistleThread() async throws {
    let setting = Setting(.success(true))
    let source = Source(LinkPreview(url: url, title: "Example"))
    let useCase = BuildLinkPreviewUseCase(setting: setting, source: source, network: network)

    #expect(try await useCase(.init(url: url, isWhistle: true)) == nil)

    #expect(source.fetched.isEmpty)
    #expect(setting.reads == 0)
  }

  @Test("fetches nothing while the setting is off")
  func fetchesNothingWhileTheSettingIsOff() async throws {
    let source = Source(LinkPreview(url: url, title: "Example"))
    let useCase = BuildLinkPreviewUseCase(
      setting: Setting(.success(false)), source: source, network: network)

    #expect(try await useCase(.init(url: url, isWhistle: false)) == nil)

    #expect(source.fetched.isEmpty)
  }

  @Test("fetches nothing while the system reports no network, so the composer never waits on it")
  func fetchesNothingOffline() async throws {
    let source = Source(LinkPreview(url: url, title: "Example"))
    network.setStatus(.noConnection)
    let useCase = BuildLinkPreviewUseCase(
      setting: Setting(.success(true)), source: source, network: network)

    #expect(try await useCase(.init(url: url, isWhistle: false)) == nil)

    #expect(source.fetched.isEmpty)
  }

  @Test("still fetches on a poor connection, which the system only hints at")
  func fetchesOnAPoorConnection() async throws {
    let preview = LinkPreview(url: url, title: "Example")
    let source = Source(preview)
    network.setStatus(.poorConnection)
    let useCase = BuildLinkPreviewUseCase(
      setting: Setting(.success(true)), source: source, network: network)

    #expect(try await useCase(.init(url: url, isWhistle: false)) == preview)
  }

  @Test("fetches in a chat with the setting on")
  func fetchesInAChatWithTheSettingOn() async throws {
    let preview = LinkPreview(url: url, title: "Example")
    let source = Source(preview)
    let useCase = BuildLinkPreviewUseCase(
      setting: Setting(.success(true)), source: source, network: network)

    #expect(try await useCase(.init(url: url, isWhistle: false)) == preview)
    #expect(source.fetched == [url])
  }

  @Test("the params say nothing about the address")
  func theParamsSayNothingAboutTheAddress() {
    #expect(
      BuildLinkPreviewUseCase.Params(url: url, isWhistle: false).description
        == "Params(isWhistle=false)")
    #expect(!"\(BuildLinkPreviewUseCase.Params(url: url, isWhistle: false))".contains("example"))
    #expect(
      !BuildLinkPreviewUseCase.Params(url: url, isWhistle: false).debugDescription.contains(
        "example"))
  }

  @Test("a setting that cannot be read is no consent: nothing is fetched")
  func aSettingThatCannotBeReadFetchesNothing() async throws {
    let source = Source(LinkPreview(url: url, title: "Example"))
    let useCase = BuildLinkPreviewUseCase(
      setting: Setting(.failure(Failure())), source: source, network: network)

    #expect(try await useCase(.init(url: url, isWhistle: false)) == nil)

    #expect(source.fetched.isEmpty)
  }

  @Test("the get and set use cases read and write the repository")
  func getAndSetUseCases() throws {
    let setting = Setting(.success(true))
    let get = GetLinkPreviewEnabledUseCase(repository: setting)
    let set = SetLinkPreviewEnabledUseCase(repository: setting)

    #expect(try get())
    try set(false)
    #expect(try !get())
  }
}
