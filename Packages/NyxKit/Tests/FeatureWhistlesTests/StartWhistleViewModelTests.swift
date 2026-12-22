import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureWhistles

/// The repositories a `StartWhistleViewModel`'s use cases run on, as nyx-android's test mocks its
/// use cases: a directory that has verified nothing yet.
@MainActor
struct StartWhistleFixture {
  static let orgId = "org_demo_news"
  static let openerDid = "did:peer:opener"
  static let conversationId = "conv-1"
  static let message = "The tender was awarded before the call for bids closed."

  let feed = DirectoryFeed()
  let directoryRepository = FakeOrgDirectoryRepository()
  let whistleRepository = FakeWhistleRepository()

  init() {
    let feed = feed
    directoryRepository.stub { $0.observeDirectory = { feed.stream() } }
  }

  static func organization(id: String = orgId, active: Bool = true) -> Organization {
    WhistleFixtures.organization(
      id: id, did: openerDid, verified: true, languages: ["en", "sr"], active: active)
  }

  /// Android's `givenDirectory`: a verified document on the device.
  func givenDirectory(_ orgs: Organization...) {
    feed.set(WhistleFixtures.directory(orgs))
  }

  func givenSendSucceeds() {
    givenSend(.success(Self.conversationId))
  }

  func givenSend(_ result: AppResult<String>) {
    whistleRepository.stub { $0.openWhistle = { _, _, _ in result } }
  }

  func givenRefresh(_ result: AppResult<OrgDirectory>) {
    directoryRepository.stub { $0.refresh = { _ in result } }
  }

  /// A view model for `orgId`, on screen.
  func makeViewModel(orgId: String = orgId) -> StartWhistleViewModel {
    let viewModel = StartWhistleViewModel(
      orgId: orgId,
      observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(
        orgDirectoryRepository: directoryRepository),
      refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(
        orgDirectoryRepository: directoryRepository),
      openWhistleUseCase: OpenWhistleUseCase(whistleRepository: whistleRepository)
    )
    viewModel.onAppear()
    return viewModel
  }

  /// What reached the repository's `openWhistle`, in order.
  var opens: [FakeWhistleRepository.Call] {
    whistleRepository.calls.filter {
      if case .openWhistle = $0 { return true }
      return false
    }
  }

  /// The forces of every revalidation, in order.
  var refreshes: [Bool] {
    directoryRepository.calls.compactMap {
      if case .refresh(let force) = $0 { return force }
      return nil
    }
  }

  static func open(_ message: String = message) -> FakeWhistleRepository.Call {
    .openWhistle(orgId: orgId, expectedDid: openerDid, firstMessage: message)
  }
}

/// The start-a-whistle form: nyx-android's `StartWhistleViewModelTest`, case for case, with the
/// same names.
///
/// Where the organisation comes from, what actually reaches `OpenWhistleUseCase`, where a success
/// navigates to, and how each kind of failure is described. Two of these pin privacy behaviour
/// rather than UX: the form issues no per-organisation request (`docs/protocols/whistles.md`,
/// "Signed directory"), and the draft is held in memory only. The use cases run for real over the
/// repository fakes, so what reaches `openWhistle` is what the repository would be handed. Where
/// Android verifies the navigation handler, these read the view model's events. The cases after
/// Android's pin what the port adds.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StartWhistleViewModelTests {
  let fixture = StartWhistleFixture()

  private func ready() async -> StartWhistleViewModel {
    let vm = fixture.makeViewModel()
    await settle(vm, feed: fixture.feed)
    return vm
  }

  @Test("should name the organisation and capture the DID the user saw")
  func namesTheOrganisation() async {
    fixture.givenDirectory(StartWhistleFixture.organization())

    let vm = fixture.makeViewModel()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(vm.state.organizationName == "Demo News")
    #expect(vm.state.organizationDid == StartWhistleFixture.openerDid)
    #expect(vm.state.organizationActive)
    #expect(vm.state.showForm)
  }

  @Test("should read the organisation from the cache without a per-organisation fetch")
  func readsFromTheCache() async {
    fixture.givenDirectory(StartWhistleFixture.organization())

    let vm = fixture.makeViewModel()
    #expect(await settle(vm, feed: fixture.feed))

    // A request timed to opening this form would announce the target in advance.
    #expect(fixture.directoryRepository.calls == [.observeDirectory])
  }

  @Test("should pin the whistle to the DID of the entry the user saw")
  func pinsTheDid() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSendSucceeds()
    let vm = await ready()

    vm.onMessageChanged(StartWhistleFixture.message)
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    // The repository refuses the open if its own re-fetch disagrees.
    #expect(fixture.opens == [StartWhistleFixture.open()])
  }

  @Test("should keep the draft out of saved state")
  func keepsTheDraftInMemory() async {
    // Android pins that the draft never reaches `SavedStateHandle`, whose bundle is written to
    // disk outside SQLCipher. The view model has no saved state to write to: what it keeps is its
    // stored properties, and the only one that holds the draft is its in-memory state.
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    vm.onMessageChanged(StartWhistleFixture.message)
    #expect(await settle(vm, feed: fixture.feed))

    #expect(vm.state.message == StartWhistleFixture.message)
    var mirror: Mirror? = Mirror(reflecting: vm)
    var holders: [String] = []
    while let current = mirror {
      for child in current.children
      where Self.holdsText(child.value, StartWhistleFixture.message, depth: 6) {
        holders.append(child.label ?? "")
      }
      mirror = current.superclassMirror
    }
    #expect(holders == ["_state"])
  }

  /// Whether `value`, or anything it holds `depth` levels down at most, is `text`.
  private static func holdsText(_ value: Any, _ text: String, depth: Int) -> Bool {
    if let string = value as? String { return string == text }
    guard depth > 0 else { return false }
    return Mirror(reflecting: value).children.contains {
      holdsText($0.value, text, depth: depth - 1)
    }
  }

  @Test("should refuse to send an empty message without a round trip")
  func refusesAnEmptyMessage() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    vm.onMessageChanged("   ")
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(vm.state.validation == .empty)
    #expect(fixture.opens.isEmpty)
  }

  @Test("should refuse to send a message past the protocol limit")
  func refusesTooLongAMessage() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    vm.onMessageChanged(String(repeating: "x", count: OpenWhistleUseCase.maxFirstMessageLength + 1))
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(vm.state.validation == .tooLong)
    #expect(vm.state.isOverLimit)
    #expect(!vm.state.canSend)
    #expect(fixture.opens.isEmpty)
  }

  @Test("should count what would be sent rather than what was typed")
  func countsWhatWouldBeSent() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    // Surrounding whitespace pushes the raw text over the limit.
    let atLimit = String(repeating: "x", count: OpenWhistleUseCase.maxFirstMessageLength)
    vm.onMessageChanged("   \(atLimit)   ")

    // The counter and the limit agree with the use case, which trims first.
    #expect(vm.state.characterCount == OpenWhistleUseCase.maxFirstMessageLength)
    #expect(!vm.state.isOverLimit)
    #expect(vm.state.canSend)
  }

  @Test("should trim the message before it leaves the device")
  func trimsTheMessage() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSendSucceeds()
    let vm = await ready()

    vm.onMessageChanged("  \(StartWhistleFixture.message)  ")
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(fixture.opens == [StartWhistleFixture.open()])
  }

  @Test("should refuse a draft made only of U+0000 without a round trip")
  func refusesANulDraft() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    // U+0000 is not whitespace, so a blank check alone would let this through.
    vm.onMessageChanged("\u{0000}\u{0000}")

    // The form offers nothing to send.
    #expect(vm.state.characterCount == 0)
    #expect(!vm.state.canSend)

    // And pressing Send anyway says why, without reaching the use case.
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))
    #expect(vm.state.validation == .empty)
    #expect(fixture.opens.isEmpty)
  }

  @Test("should refuse a draft of U+0000 and whitespace as empty")
  func refusesANulAndWhitespaceDraft() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    vm.onMessageChanged("\u{0000} \n\t\u{0000} ")
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(vm.state.characterCount == 0)
    #expect(!vm.state.canSend)
    #expect(vm.state.validation == .empty)
    #expect(fixture.opens.isEmpty)
  }

  @Test("should send the draft without U+0000")
  func sendsWithoutNul() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSendSucceeds()
    let vm = await ready()

    vm.onMessageChanged("\u{0000}  \(StartWhistleFixture.message)\u{0000}  ")
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(fixture.opens == [StartWhistleFixture.open()])
  }

  @Test("should not count U+0000 toward the limit")
  func doesNotCountNul() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()

    let atLimit = String(repeating: "x", count: OpenWhistleUseCase.maxFirstMessageLength)
    vm.onMessageChanged("\(atLimit)\u{0000}\u{0000}")

    #expect(vm.state.characterCount == OpenWhistleUseCase.maxFirstMessageLength)
    #expect(!vm.state.isOverLimit)
    #expect(vm.state.canSend)
  }

  @Test("should open the new conversation and clear the flow off the back stack on success")
  func opensTheConversation() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSendSucceeds()
    let vm = await ready()
    let log = EventLog(vm.events)

    vm.onMessageChanged(StartWhistleFixture.message)
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    // The event is the one that drops the directory, the detail and the form off the stack.
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateToChat(conversationId: StartWhistleFixture.conversationId)])
    #expect(!vm.state.isSending)
    #expect(vm.state.message == "")
  }

  @Test("should describe an unreachable directory as such")
  func describesAnUnreachableDirectory() async {
    await assertSendErrorMaps(.directoryUnavailable(), .directoryUnavailable)
  }

  @Test("should describe a rejected signature as such")
  func describesARejectedSignature() async {
    await assertSendErrorMaps(.directorySignatureInvalid(), .signatureInvalid)
  }

  @Test("should describe a changed entry as such")
  func describesAChangedEntry() async {
    await assertSendErrorMaps(.directoryEntryChanged(), .entryChanged)
  }

  @Test("should refresh the entry and keep the draft when the entry changed")
  func refreshesAChangedEntry() async {
    // Given a form pinned to the old DID, and a directory that now carries a new one
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSend(.error(.directoryEntryChanged()))
    let vm = await ready()
    fixture.givenRefresh(
      .success(
        WhistleFixtures.directory([
          WhistleFixtures.organization(
            id: StartWhistleFixture.orgId, did: "did:peer:new", verified: true,
            languages: ["en", "sr"], active: true)
        ])))
    let log = EventLog(vm.events)

    // When
    vm.onMessageChanged(StartWhistleFixture.message)
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    // Then the refresh is forced, the fresh DID is on screen, the draft is intact and the error
    // says to check and send again
    #expect(fixture.refreshes.last == true)
    #expect(vm.state.sendError == .entryChanged)
    #expect(vm.state.organizationDid == "did:peer:new")
    #expect(vm.state.message == StartWhistleFixture.message)
    #expect(!vm.state.isSending)
    #expect(log.events.isEmpty)
  }

  @Test("should describe an organisation that stopped accepting as such")
  func describesAnInactiveOrganisation() async {
    await assertSendErrorMaps(.organizationInactive(), .orgInactive)
  }

  @Test("should describe a connectivity failure as such")
  func describesAConnectivityFailure() async {
    await assertSendErrorMaps(.networkError(), .network)
  }

  @Test("should fall back to the generic failure for anything else")
  func fallsBackToGeneric() async {
    await assertSendErrorMaps(.unknownError(), .generic)
  }

  @Test("should keep the draft when sending fails")
  func keepsTheDraftOnFailure() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSend(.error(.networkError()))
    var vm: StartWhistleViewModel? = await ready()
    let log = EventLog(vm!.events)

    vm!.onMessageChanged(StartWhistleFixture.message)
    vm!.onSendClicked()
    #expect(await settle(vm!, feed: fixture.feed))

    #expect(vm!.state.message == StartWhistleFixture.message)
    // The log ends with the view model, so every event it sent is in it by then.
    vm!.clear()
    vm = nil
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
  }

  @Test("should clear the last failure as soon as the message is edited")
  func clearsTheFailureOnEdit() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSend(.error(.networkError()))
    let vm = await ready()
    vm.onMessageChanged(StartWhistleFixture.message)
    vm.onSendClicked()
    await settle(vm, feed: fixture.feed)
    #expect(vm.state.sendError == .network)

    vm.onMessageChanged("\(StartWhistleFixture.message)!")

    #expect(vm.state.sendError == nil)
    #expect(vm.state.validation == nil)
  }

  @Test("should refuse to send to an organisation that is no longer accepting")
  func refusesAnInactiveOrganisation() async {
    fixture.givenDirectory(StartWhistleFixture.organization(active: false))
    let vm = await ready()

    vm.onMessageChanged(StartWhistleFixture.message)
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(!vm.state.canSend)
    #expect(vm.state.sendError == .orgInactive)
    #expect(fixture.opens.isEmpty)
  }

  @Test("should refuse to send when the organisation has left the verified directory")
  func refusesAWithdrawnOrganisation() async {
    // A directory that no longer carries this entry.
    fixture.givenDirectory(StartWhistleFixture.organization(id: "org_other"))

    let vm = fixture.makeViewModel()
    #expect(await settle(vm, feed: fixture.feed))

    // There is no DID to pin the whistle to, so the form does not offer to send.
    #expect(vm.state.showLoadError)
    #expect(vm.state.loadError == .orgNotListed)
    #expect(vm.state.organizationDid == "")
  }

  @Test("should end the retry spinner when the refresh returns an unchanged directory")
  func retryEndsOnAnUnchangedDirectory() async {
    // A form that failed to find its organisation…
    fixture.givenDirectory(StartWhistleFixture.organization(id: "org_other"))
    let vm = await ready()
    // …and a revalidation that returns the same document again, as a 304 does.
    fixture.givenRefresh(.success(WhistleFixtures.directory([StartWhistleFixture.organization()])))

    vm.onRetryLoad()
    #expect(await settle(vm, feed: fixture.feed))

    // The result is fed straight through rather than awaited on a stream that will not emit an
    // equal value.
    #expect(!vm.state.isLoadingOrganization)
    #expect(vm.state.showForm)
    #expect(vm.state.organizationDid == StartWhistleFixture.openerDid)
  }

  @Test("should end the retry spinner when an unchanged directory still omits the organisation")
  func retryEndsWhenStillOmitted() async {
    fixture.givenDirectory(StartWhistleFixture.organization(id: "org_other"))
    let vm = await ready()
    fixture.givenRefresh(
      .success(WhistleFixtures.directory([StartWhistleFixture.organization(id: "org_other")])))

    vm.onRetryLoad()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(!vm.state.isLoadingOrganization)
    #expect(vm.state.showLoadError)
    #expect(vm.state.loadError == .orgNotListed)
  }

  @Test("should surface a failure to load the directory with a retry")
  func surfacesALoadFailure() async {
    fixture.givenRefresh(.error(.directoryUnavailable()))

    let vm = fixture.makeViewModel()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(vm.state.showLoadError)
    #expect(!vm.state.showForm)
    #expect(vm.state.loadError == .directoryUnavailable)
    #expect(vm.state.loadError?.isRetryable == true)
    #expect(fixture.refreshes == [false])
  }

  private func assertSendErrorMaps(
    _ error: AppError, _ expected: WhistleError, sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSend(.error(error))
    let vm = await ready()
    fixture.givenRefresh(.success(WhistleFixtures.directory([StartWhistleFixture.organization()])))

    vm.onMessageChanged(StartWhistleFixture.message)
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed), sourceLocation: sourceLocation)

    #expect(vm.state.sendError == expected, sourceLocation: sourceLocation)
    #expect(!vm.state.isSending, sourceLocation: sourceLocation)
  }

  // MARK: The port's own cases

  @Test("fails a blank organisation id at once, without observing the directory")
  func failsABlankId() async {
    let vm = fixture.makeViewModel(orgId: " ")

    #expect(!vm.state.isLoadingOrganization)
    #expect(vm.state.loadError == .generic)
    #expect(fixture.directoryRepository.calls.isEmpty)

    vm.onRetryLoad()
    #expect(fixture.directoryRepository.calls.isEmpty)
    #expect(vm.state.loadError == .generic)
  }

  @Test("observes nothing before the form first appears, and observes once however often it does")
  func observesOnFirstAppearance() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = StartWhistleViewModel(
      orgId: StartWhistleFixture.orgId,
      observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(
        orgDirectoryRepository: fixture.directoryRepository),
      refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(
        orgDirectoryRepository: fixture.directoryRepository),
      openWhistleUseCase: OpenWhistleUseCase(whistleRepository: fixture.whistleRepository)
    )
    #expect(fixture.directoryRepository.calls.isEmpty)

    vm.onAppear()
    vm.onAppear()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(fixture.directoryRepository.calls == [.observeDirectory])
  }

  @Test("marks the send in progress inside the call, and ignores a second Send while it is")
  func ignoresASecondSend() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    fixture.givenSendSucceeds()
    let vm = await ready()
    vm.onMessageChanged(StartWhistleFixture.message)

    vm.onSendClicked()
    #expect(vm.state.isSending)
    #expect(!vm.state.canSend)
    vm.onSendClicked()
    #expect(await settle(vm, feed: fixture.feed))

    #expect(fixture.opens == [StartWhistleFixture.open()])
  }

  @Test("follows the directory as it changes")
  func followsTheDirectory() async {
    fixture.givenDirectory(StartWhistleFixture.organization())
    let vm = await ready()
    #expect(vm.state.organizationActive)

    fixture.givenDirectory(StartWhistleFixture.organization(active: false))
    #expect(await settle(vm, feed: fixture.feed))

    #expect(!vm.state.organizationActive)
    #expect(!vm.state.canSend)
  }
}

struct StartWhistleUpdateRequiredTests {
  @Test(
    "can send a filled form only while the mediator takes this build",
    arguments: [(updateRequired: false, canSend: true), (updateRequired: true, canSend: false)])
  func canSend(updateRequired: Bool, canSend: Bool) {
    let state = StartWhistleUiState(
      isLoadingOrganization: false, organizationDid: "did:example:org", organizationActive: true,
      message: "hello", updateRequired: updateRequired)

    #expect(state.canSend == canSend)
  }
}
