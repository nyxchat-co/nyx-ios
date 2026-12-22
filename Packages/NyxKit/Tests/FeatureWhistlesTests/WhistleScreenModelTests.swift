import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import FeatureWhistles

/// The values the whistle screens and their components pick from their state: which body each
/// screen draws, which text and colour, which link may open, and the search pause they share.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WhistleScreenModelTests {
  private static let english = Locale(identifier: "en_US")

  // MARK: WhistleError

  @Test(
    "maps the five whistle failures and connectivity to their own case, and the rest to generic")
  func mapsAppErrors() {
    #expect(WhistleError(.directoryUnavailable()) == .directoryUnavailable)
    #expect(WhistleError(.directorySignatureInvalid()) == .signatureInvalid)
    #expect(WhistleError(.directoryExpired()) == .directoryExpired)
    #expect(WhistleError(.directoryEntryChanged()) == .entryChanged)
    #expect(WhistleError(.organizationInactive()) == .orgInactive)
    #expect(WhistleError(.networkError()) == .network)
    #expect(WhistleError(.unknownError()) == .generic)
    #expect(WhistleError(.generalError(message: "boom")) == .generic)
  }

  @Test("offers a retry only for failures that can go away on their own")
  func retryableFailures() {
    let retryable = WhistleError.allCases.filter(\.isRetryable)
    #expect(
      Set(retryable) == [
        .directoryUnavailable, .directoryExpired, .network, .generic, .orgNotListed,
      ]
    )
  }

  @Test("words a generic failure by where it happened, and every other failure alike everywhere")
  func messageKeys() {
    #expect(WhistleError.generic.directoryMessageKey == .whistlesErrorGeneric)
    #expect(WhistleError.generic.openMessageKey == .whistlesErrorOpenFailed)
    #expect(WhistleError.generic.organizationMessageKey == .errorStateBodyDevice)

    for error in WhistleError.allCases where error != .generic {
      #expect(error.directoryMessageKey == error.openMessageKey)
      #expect(error.directoryMessageKey == error.organizationMessageKey)
    }
    let shared = WhistleError.allCases.filter { $0 != .generic }.map(\.directoryMessageKey)
    #expect(Set(shared).count == shared.count)
  }

  // MARK: Whistles tab

  @Test("draws the tab's bodies in the order Android's when tries them")
  func whistlesRenderPaths() {
    let whistle = WhistlesFixture.conversation("w1", .whistle, "Demo News")

    #expect(WhistlesRenderPath(WhistlesUiState(isLoadingWhistles: true)) == .loading)
    #expect(WhistlesRenderPath(WhistlesUiState()) == .empty)
    #expect(WhistlesRenderPath(WhistlesUiState(loadFailed: true)) == .loadFailed)
    #expect(
      WhistlesRenderPath(WhistlesUiState(filteredWhistles: [whistle], loadFailed: true)) == .list)
    #expect(WhistlesRenderPath(WhistlesUiState(filteredWhistles: [whistle])) == .list)
    #expect(
      WhistlesRenderPath(WhistlesUiState(searchQuery: "x", isSearchActive: true)) == .searchEmpty)
    // An open search with nothing typed keeps the list, even an empty one.
    #expect(WhistlesRenderPath(WhistlesUiState(isSearchActive: true)) == .list)
    #expect(
      WhistlesRenderPath(WhistlesUiState(isSearchActive: true, isLoadingWhistles: true)) == .list)
  }

  @Test("labels a pending and a closed whistle, and leaves an active one bare")
  func statusChips() {
    #expect(WhistleRow.statusChip(.pending) == .whistlePending)
    #expect(WhistleRow.statusChip(.closed) == .whistleClosed)
    #expect(WhistleRow.statusChip(.active) == nil)
  }

  @Test("previews an attachment without a caption by its kind, and anything else by its text")
  func previews() {
    func message(_ content: String, _ type: MessageType) -> Message {
      Message(
        id: "m", conversationId: "w1", senderId: "org", content: content, timestamp: 1_000,
        status: .delivered, type: type)
    }

    #expect(WhistleRow.previewKey(message(" ", .image)) == .attachmentPreviewPhoto)
    #expect(WhistleRow.previewKey(message("", .video)) == .attachmentPreviewVideo)
    #expect(WhistleRow.previewKey(message("", .audio)) == .attachmentPreviewVoice)
    #expect(WhistleRow.previewKey(message("", .file)) == .attachmentPreviewFile)
    #expect(WhistleRow.previewKey(message("", .text)) == nil)
    #expect(WhistleRow.previewKey(message("The scan", .image)) == nil)

    var whistle = WhistlesFixture.conversation(
      "w1", .whistle, "Demo News", .pending, lastMessage: message("", .image))
    whistle.avatarUrl = "https://mediator.example/logos/demo.png"
    let model = WhistleRow.model(whistle)
    #expect(model.title == "Demo News")
    #expect(model.lastMessage?.preview == L10n.string(.attachmentPreviewPhoto))
    #expect(model.lastMessage?.timestamp == Date(timeIntervalSince1970: 1))
    #expect(model.status == .whistlePending)
    #expect(
      model.avatar == .organization(logoURL: URL(string: "https://mediator.example/logos/demo.png"))
    )
  }

  @Test("draws a logo only from an https URL")
  func logoOnlyOverHttps() {
    var whistle = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    whistle.avatarUrl = "http://mediator.example/logos/demo.png"

    #expect(WhistleRow.model(whistle).avatar == .organization(logoURL: nil))
  }

  // MARK: Directory

  @Test("draws the directory's bodies in the order Android's when tries them")
  func directoryRenderPaths() {
    let news = OrgListItemUi(OrgDirectoryFixture.news())

    #expect(OrgDirectoryRenderPath(OrgDirectoryUiState()) == .loading)
    #expect(
      OrgDirectoryRenderPath(OrgDirectoryUiState(isLoading: false, error: .network))
        == .fullScreenError)
    #expect(OrgDirectoryRenderPath(OrgDirectoryUiState(isLoading: false)) == .emptyDirectory)
    #expect(
      OrgDirectoryRenderPath(OrgDirectoryUiState(isLoading: false, organizations: [news]))
        == .noMatches)
    #expect(
      OrgDirectoryRenderPath(
        OrgDirectoryUiState(
          isLoading: false, organizations: [news], visibleOrganizations: [news])) == .list)
  }

  @Test("shows the offline hint for a reachability failure and the failure's own words otherwise")
  func directoryBanner() {
    let news = OrgListItemUi(OrgDirectoryFixture.news())
    func banner(_ error: WhistleError?, organizations: [OrgListItemUi] = [news])
      -> DirectoryBannerModel?
    {
      DirectoryBannerModel(
        OrgDirectoryUiState(isLoading: false, organizations: organizations, error: error))
    }

    #expect(banner(nil) == nil)
    // With nothing cached the failure takes the screen, not a banner.
    #expect(banner(.network, organizations: []) == nil)

    let offline = banner(.directoryUnavailable)
    #expect(offline?.messageKey == .whistlesDirectoryOfflineHint)
    #expect(offline?.isRetryable == true)

    let rejected = banner(.signatureInvalid)
    #expect(rejected?.messageKey == .whistlesErrorSignatureInvalid)
    #expect(rejected?.isRetryable == false)
  }

  @Test("names the query that matched nothing, or the filters when nothing was typed")
  func noMatchesMessage() {
    #expect(
      DirectoryNoMatches.message(OrgDirectoryUiState(searchQuery: "  tender "))
        == L10n.string(.whistlesDirectoryNoMatches, "tender"))
    #expect(
      DirectoryNoMatches.message(OrgDirectoryUiState(searchQuery: "  "))
        == L10n.string(.whistlesDirectoryNoMatchesFilters))
  }

  @Test("an unselected chip is a solid muted gray with dimmed text")
  func filterChipColors() {
    let scheme = NyxTheme.dark.colorScheme

    #expect(
      GrayTone.muted.color(in: NyxPalette.dark)
        == NyxPalette.dark.content.copy(alpha: 0.12).compositeOver(NyxPalette.dark.background))
    #expect(WhistleFilterChip.unselectedContent(in: scheme) == scheme.onSurface.copy(alpha: 0.75))

    #expect(
      WhistleFilterChip.stateDescription(selected: true)
        == L10n.string(.whistlesFilterStateSelected))
    #expect(
      WhistleFilterChip.stateDescription(selected: false)
        == L10n.string(.whistlesFilterStateNotSelected))
  }

  @Test("tints the tab's spinner at the loading alpha and every other one at the secondary alpha")
  func spinnerTint() {
    let scheme = NyxTheme.dark.colorScheme

    #expect(WhistleSpinner().alpha == 0.75)
    #expect(WhistleSpinner.tint(alpha: 0.75, in: scheme) == scheme.onBackground.copy(alpha: 0.75))
    #expect(WhistleDefaults.progressAlpha == 0.7)
    #expect(WhistleSpinner.tint(alpha: 0.7, in: scheme) == scheme.onBackground.copy(alpha: 0.7))
  }

  @Test("draws every glass card as a faint onSurface wash with one hairline")
  func glassCardColors() {
    let scheme = NyxTheme.dark.colorScheme

    #expect(WhistleGlassCard().fillAlpha == 0.05)
    #expect(
      WhistleGlassCard.colors(fillAlpha: WhistleDefaults.surfaceAlpha, in: scheme)
        == WhistleGlassCard.Colors(
          fill: scheme.onSurface.copy(alpha: 0.05), border: scheme.onSurface.copy(alpha: 0.15)))
    // The message field's brighter wash keeps the same hairline.
    #expect(
      WhistleGlassCard.colors(fillAlpha: WhistleDefaults.fieldAlpha, in: scheme)
        == WhistleGlassCard.Colors(
          fill: scheme.onSurface.copy(alpha: 0.08), border: scheme.onSurface.copy(alpha: 0.15)))
    #expect(WhistleGlassCard.shape.cornerSize.width == NyxDimensions.cornerRadiusXLarge)
  }

  @Test("dims an organisation not taking whistles and says so, and drops blank lines")
  func orgListItem() {
    #expect(OrgListItem.contentAlpha(active: true) == 1)
    #expect(OrgListItem.contentAlpha(active: false) == 0.45)

    let lines = OrgListItem.lines(description: " ", responseTimeHint: "  ", active: false)
    #expect(lines.description == nil)
    #expect(lines.responseTimeHint == nil)
    #expect(lines.showsInactive)

    let full = OrgListItem.lines(
      description: "Tracks spending.", responseTimeHint: "Within a day", active: true)
    #expect(full.description == "Tracks spending.")
    #expect(full.responseTimeHint == "Within a day")
    #expect(!full.showsInactive)
  }

  // MARK: Detail

  @Test("draws the detail's bodies in the order Android's when tries them")
  func detailRenderPaths() {
    let organization = OrgDetailUi(OrgDetailFixture.organization())

    #expect(OrgDetailRenderPath(OrgDetailUiState()) == .loading)
    #expect(OrgDetailRenderPath(OrgDetailUiState(isLoading: false, error: .generic)) == .error)
    #expect(
      OrgDetailRenderPath(OrgDetailUiState(isLoading: false, organization: organization))
        == .content)
    #expect(OrgDetailRenderPath(OrgDetailUiState(isLoading: false)) == .nothing)
  }

  @Test("states the verification, joins lists with Android's \", \", and leaves out empty lines")
  func detailLines() {
    let lines = OrgDetailLines(
      OrgDetailUi(OrgDetailFixture.organization()), locale: Self.english)
    #expect(lines.verificationStatusKey == .whistlesOrgVerified)
    #expect(lines.description == "An investigative desk covering public procurement.")
    #expect(lines.kind == L10n.string(.whistlesKindMedia))
    #expect(
      lines.topics
        == "\(L10n.string(.whistlesTopicCorruption)), \(L10n.string(.whistlesTopicPublicProcurement))"
    )
    #expect(lines.languages == "English, Serbian")
    #expect(lines.countries == "Serbia")
    #expect(lines.responseTimeHint == "Usually replies within 2 working days")
    #expect(lines.retentionDays == 90)
    #expect(lines.policyUrl == "https://example.org/policy")
    #expect(lines.website == "https://example.org")

    // Every language joins with ", ", where its own list would end in "y" (Spanish).
    let spanish = Locale(identifier: "es_ES")
    var three = OrgDetailUi(OrgDetailFixture.organization())
    three.topics = ["corruption", "finance", "health"]
    three.languages = ["en", "sr", "es"]
    three.countries = ["ES", "DE"]
    let joined = OrgDetailLines(three, locale: spanish)
    #expect(
      joined.topics
        == [.whistlesTopicCorruption, .whistlesTopicFinance, .whistlesTopicHealth].map {
          L10n.string($0)
        }.joined(separator: ", "))
    #expect(joined.countries == "España, Alemania")
    let names = ["en", "sr", "es"].map { languageDisplayName($0, locale: spanish) }
    #expect(joined.languages == "\(names[0]), \(names[1]), \(names[2])")

    var bare = OrgDetailUi(OrgDetailFixture.organization(verified: false))
    bare.description = " "
    bare.kind = "from_the_future"
    bare.topics = ["from_the_future"]
    bare.languages = []
    bare.countries = []
    bare.responseTimeHint = " "
    bare.retentionDays = 0
    bare.policyUrl = nil
    bare.website = nil
    let empty = OrgDetailLines(bare, locale: Self.english)
    #expect(empty.verificationStatusKey == .whistlesOrgUnverified)
    #expect(empty.description == nil)
    #expect(empty.kind == nil)
    #expect(empty.topics == nil)
    #expect(empty.languages == nil)
    #expect(empty.countries == L10n.string(.whistlesOrgInternational))
    #expect(empty.responseTimeHint == nil)
    #expect(empty.retentionDays == nil)
    #expect(empty.policyUrl == nil)
    #expect(empty.website == nil)
  }

  @Test("opens only an https link, and only through the opener it is given")
  func opensOnlyHttps() async {
    var opened: [URL] = []
    let openURL: @MainActor (URL) async -> Bool = { url in
      opened.append(url)
      return true
    }

    #expect(ExternalLinkOpener.open("http://example.org/policy", openURL: openURL) == nil)
    #expect(ExternalLinkOpener.open("HTTPS://example.org/policy", openURL: openURL) == nil)
    #expect(ExternalLinkOpener.open("javascript:alert(1)", openURL: openURL) == nil)
    #expect(opened.isEmpty)

    await ExternalLinkOpener.open("https://example.org/policy", openURL: openURL)?.value
    #expect(opened == [URL(string: "https://example.org/policy")])

    // An opener that cannot open the link fails quietly.
    await ExternalLinkOpener.open("https://example.org", openURL: { _ in false })?.value
  }

  @Test("keeps an https link and drops any other")
  func httpsOnly() {
    #expect(ExternalLink.httpsOnly("https://example.org") == "https://example.org")
    #expect(ExternalLink.httpsOnly("http://example.org") == nil)
    #expect(ExternalLink.httpsOnly(" https://example.org") == nil)
    #expect(ExternalLink.urlToOpen("https://example.org")?.host() == "example.org")
    #expect(ExternalLink.urlToOpen("mailto:desk@example.org") == nil)
  }

  // MARK: Start a whistle

  @Test("draws the form's bodies in the order Android's when tries them")
  func startRenderPaths() {
    #expect(StartWhistleRenderPath(StartWhistleUiState()) == .loading)
    #expect(
      StartWhistleRenderPath(
        StartWhistleUiState(isLoadingOrganization: false, loadError: .orgNotListed)) == .loadError)
    #expect(StartWhistleRenderPath(StartWhistleUiState(isLoadingOrganization: false)) == .form)
  }

  @Test("explains and labels the form from its state")
  func startTexts() {
    let max = OpenWhistleUseCase.maxFirstMessageLength
    let idle = StartWhistleTexts(
      StartWhistleUiState(
        isLoadingOrganization: false, organizationDid: "did:peer:opener", organizationActive: true,
        message: "  Hello  "))
    #expect(idle.validation == nil)
    #expect(idle.sendError == nil)
    #expect(!idle.showsInactiveExplanation)
    #expect(idle.sendLabel == L10n.string(.whistlesStartSend))

    let failed = StartWhistleTexts(
      StartWhistleUiState(
        isLoadingOrganization: false, organizationActive: false,
        message: String(repeating: "x", count: max + 1), isSending: true,
        sendError: .generic, validation: .tooLong))
    #expect(failed.validation == L10n.string(.whistlesStartErrorTooLong, max))
    #expect(failed.sendError == L10n.string(.whistlesErrorOpenFailed))
    #expect(failed.showsInactiveExplanation)
    #expect(failed.sendLabel == L10n.string(.whistlesStartSending))

    let empty = StartWhistleTexts(
      StartWhistleUiState(isLoadingOrganization: false, validation: .empty))
    #expect(empty.validation == L10n.string(.whistlesStartErrorEmpty))
  }

  @Test("shows the too-long reason only once a draft passes the limit")
  func startTooLongReason() {
    let max = OpenWhistleUseCase.maxFirstMessageLength
    let atLimit = StartWhistleTexts(
      StartWhistleUiState(
        isLoadingOrganization: false, organizationDid: "did:peer:opener", organizationActive: true,
        message: String(repeating: "x", count: max)))
    #expect(atLimit.validation == nil)

    // Send is disabled over the limit, so the reason is there without pressing it
    let over = StartWhistleTexts(
      StartWhistleUiState(
        isLoadingOrganization: false, organizationDid: "did:peer:opener", organizationActive: true,
        message: String(repeating: "x", count: max + 1)))
    #expect(over.validation == L10n.string(.whistlesStartErrorTooLong, max))
  }

  @Test("names a language in the reader's locale, capitalised, and falls back to the tag")
  func languageNames() {
    #expect(languageDisplayName("en", locale: Self.english) == "English")
    #expect(languageDisplayName("sr", locale: Self.english) == "Serbian")
    #expect(languageDisplayName("pt-BR", locale: Self.english) == "Portuguese")
    #expect(languageDisplayName("de", locale: Locale(identifier: "de_DE")) == "Deutsch")
    // French writes language names in lower case; the list capitalises the first letter.
    #expect(languageDisplayName("en", locale: Locale(identifier: "fr_FR")) == "Anglais")
    // A tag with no language to name is shown as itself.
    #expect(languageDisplayName("x", locale: Self.english) == "X")
    #expect(languageDisplayName("und", locale: Self.english) == "UND")
    #expect(languageDisplayName("", locale: Self.english) == "")
  }

  // MARK: The search pause

  @Test("passes a query on after its pause, drops one a newer query replaced, and none twice")
  func searchQueryDebounce() async {
    let clock = TestClock()
    let debounce = SearchQueryDebounce(clock: clock) { query in
      KotlinText.isBlank(query) ? .zero : .milliseconds(300)
    }
    var emitted: [String] = []
    debounce.start(
      launch: { block in Task { @MainActor in try? await block() } },
      onQuery: { emitted.append($0) })

    // A zero pause passes the query on inside the call.
    #expect(emitted == [""])
    #expect(debounce.debouncedQuery == "")

    // Each wait is a sleeper on the clock, due 300 ms after its query.
    func sleeping(until milliseconds: Int64) async -> Bool {
      await waitUntil {
        clock.sleeperCount == 1
          && clock.nextDeadline == TestClock.Instant(offset: .milliseconds(milliseconds))
      }
    }

    debounce.set("wat")
    #expect(await sleeping(until: 300))
    clock.advance(by: .milliseconds(200))
    debounce.set("watch")
    #expect(debounce.query == "watch")
    #expect(await sleeping(until: 500))
    clock.advance(by: .milliseconds(299))
    #expect(emitted == [""])

    clock.advance(by: .milliseconds(1))
    #expect(await waitUntil { emitted == ["", "watch"] })

    // The same query again, and a query equal to the one already out, pass nothing on.
    debounce.set("watch")
    #expect(clock.sleeperCount == 0)
    debounce.set("")
    debounce.set("watch")
    #expect(await sleeping(until: 800))
    clock.advance(by: .milliseconds(300))
    #expect(await waitUntil { emitted.count == 4 })
    #expect(emitted == ["", "watch", "", "watch"])
  }

  @Test("waits for nothing before it starts, and starts once")
  func searchQueryDebounceStart() {
    let clock = TestClock()
    let debounce = SearchQueryDebounce(clock: clock) { _ in .zero }
    var emitted: [String] = []

    debounce.set("typed early")
    #expect(debounce.debouncedQuery == nil)

    let launch: SearchQueryDebounce.Launch = { block in Task { @MainActor in try? await block() } }
    debounce.start(launch: launch, onQuery: { emitted.append($0) })
    debounce.start(launch: launch, onQuery: { emitted.append("second \($0)") })

    #expect(emitted == ["typed early"])
  }
}

/// The port of nyx-android's `OrgDetailHazeTest`: the organisation's page is blurred behind the
/// link confirmation, read as the state flag the screen blurs by.
struct OrgDetailHazeTests {
  @Test("should blur behind the link confirmation while a link is pending")
  func detailBlur() {
    #expect(!OrgDetailUiState().isModalVisible)
    #expect(OrgDetailUiState(pendingLinkUrl: "https://example.org").isModalVisible)
  }
}
