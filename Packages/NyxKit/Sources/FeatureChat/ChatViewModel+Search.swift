import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// Searching the conversation.
extension ChatViewModel {
  /// Opens search mode with an empty field.
  public func onSearchStarted() {
    state.isSearching = true
    resetSearch()
  }

  /// The field changed. The text is kept at once; the scan waits for typing to pause, so a long
  /// history is not walked for every keystroke.
  public func onSearchQueryChanged(_ query: String) {
    searchJob?.cancel()
    // A jump to a match of the last query that is still waiting for its window goes with it
    cancelPendingJump()
    state.isJumping = false
    let needle = KotlinText.trim(query)
    if needle.isEmpty {
      state.searchQuery = query
      state.searchedQuery = ""
      state.searchMatchIds = []
      state.searchIndex = 0
      clearScrollToMessage()
      return
    }
    state.searchQuery = query
    searchJob = launchWithErrorHandling { [self] in
      try await clock.sleep(for: Self.searchDebounce)
      try await runSearch(needle, keepMatchId: nil)
    }
  }

  /// Scans the whole conversation, a page of `searchPage` rows at a time, and publishes the ids of
  /// the matches. The reads and the matching run off the main actor (`scan`), and only the
  /// matching ids are kept, so the history is never held whole. The job is cancelled by the next
  /// keystroke or change, and the check on the way back keeps a stale scan from landing.
  ///
  /// - Parameter keepMatchId: the match to stay on when the scan is a refresh; nil for a new
  ///   query, which starts on the newest match and scrolls to it. A refresh stays on the match
  ///   the reader is on when the scan lands, which is `keepMatchId` only when no older or newer
  ///   tap came in while it ran.
  private func runSearch(_ needle: String, keepMatchId: String?) async throws {
    let ids: [String]
    do {
      ids = try await Self.scan(
        conversationId: conversationId, needle: needle, pages: getChatMessagesUseCase)
      try Task.checkCancellation()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.error("Failed to read the conversation for search: \(errorTypeName(error))")
      // No matches and no "no results" either: the scan did not finish, and the bar says so
      state.searchedQuery = ""
      state.searchMatchIds = []
      state.searchIndex = 0
      messageSource.send(.chatSearchFailed)
      return
    }
    let previousIndex = state.searchIndex
    // The match to stay on is read as the scan lands: a tap on older or newer while it ran has
    // moved the reader, and the match captured at its start would pull them back
    let keep = keepMatchId.map { state.currentSearchMatchId ?? $0 }
    let index: Int
    if let keep {
      index =
        ids.firstIndex { KotlinText.equals($0, keep) }
        ?? min(previousIndex, max(ids.count - 1, 0))
    } else {
      index = 0
    }
    state.searchedQuery = needle
    state.searchMatchIds = ids
    state.searchIndex = index
    // A refresh leaves the list where the reader put it, unless the match it was on is gone.
    // Each landing is a jump of its own: a query whose newest match is the one the list is on
    // already still takes the list there
    let current = ids.indices.contains(index) ? ids[index] : nil
    if let current, keep.map({ !KotlinText.equals(current, $0) }) ?? true {
      jumpToMessage(current, repeatable: true)
    }
  }

  /// The ids of the messages of `conversationId` that match `needle`, newest first, read in pages
  /// of `searchPage`. Pages come oldest first and each page's matches newest first, so the pages
  /// are joined last to first.
  @concurrent
  private static func scan(
    conversationId: String, needle: String, pages: GetChatMessagesUseCase
  ) async throws -> [String] {
    var perPage: [[String]] = []
    var afterTimestamp = Int64.min
    var afterId = ""
    while true {
      try Task.checkCancellation()
      let page = try await pages.searchablePage(
        conversationId: conversationId, afterTimestamp: afterTimestamp, afterId: afterId,
        limit: searchPage)
      guard let last = page.last else { break }
      perPage.append(ChatSearch.findMatchingIds(page, query: needle))
      if page.count < searchPage { break }
      afterTimestamp = last.timestamp
      afterId = last.id
    }
    return perPage.reversed().flatMap { $0 }
  }

  /// Messages arrived, changed or went while a query is showing: the counts follow, and the
  /// current match stays the same message rather than the same position.
  ///
  /// Nothing to do while a newer query is still waiting out its debounce; that scan reads the
  /// messages when it runs.
  func refreshSearchForNewMessages() {
    guard state.isSearching, !state.searchedQuery.isEmpty else { return }
    guard KotlinText.equals(state.searchedQuery, KotlinText.trim(state.searchQuery)) else {
      return
    }
    let needle = state.searchedQuery
    let keep = state.currentSearchMatchId
    searchJob?.cancel()
    searchJob = launchWithErrorHandling { [self] in
      try await runSearch(needle, keepMatchId: keep)
    }
  }

  /// Moves to the next older match; stays on the oldest.
  public func onSearchOlder() {
    guard state.canSearchOlder else { return }
    moveSearch(to: state.searchIndex + 1)
  }

  /// Moves to the next newer match; stays on the newest.
  public func onSearchNewer() {
    guard state.canSearchNewer else { return }
    moveSearch(to: state.searchIndex - 1)
  }

  private func moveSearch(to index: Int) {
    state.searchIndex = index
    if let current = state.currentSearchMatchId { jumpToMessage(current, repeatable: true) }
  }

  /// Leaves search mode, which also takes every highlight off the bubbles. A jump to a match that
  /// is still waiting for its window is dropped, or it would scroll the list after the search
  /// went.
  public func onSearchClosed() {
    searchJob?.cancel()
    cancelPendingJump()
    state.isJumping = false
    state.isSearching = false
    resetSearch()
    clearScrollToMessage()
  }

  /// The search as it is before a query: nothing typed, nothing found.
  private func resetSearch() {
    state.searchQuery = ""
    state.searchedQuery = ""
    state.searchMatchIds = []
    state.searchIndex = 0
  }
}
