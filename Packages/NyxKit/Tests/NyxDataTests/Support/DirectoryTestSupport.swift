import NyxFoundation
import NyxProtocol
import os

@testable import NyxData

extension AppResult {
  /// The value of a success, or nil: Kotlin's `(result as Result.Success).data`.
  var successValue: Value? {
    switch self {
    case .success(let value): value
    case .error, .loading: nil
    }
  }

  /// The error of a failure, or nil: Kotlin's `(result as Result.Error).exception`.
  var appError: AppError? {
    switch self {
    case .error(let error): error
    case .success, .loading: nil
    }
  }
}

/// A `DirectoryFetching` that records each fetch and answers as the test scripts it: the Mockito
/// mock of Android's `OrgDirectoryDataSource`. Unscripted, both fetches fail as unavailable.
final class FakeDirectoryFetching: DirectoryFetching {
  struct DirectoryCall: Sendable, Equatable {
    let etag: String?
    let minVersion: Int64
  }

  struct OrganizationCall: Sendable, Equatable {
    let orgId: String
    let minVersion: Int64
  }

  private struct State: Sendable {
    var directoryCalls: [DirectoryCall] = []
    var organizationCalls: [OrganizationCall] = []
    var directory: @Sendable () async -> AppResult<DirectoryFetch> = {
      .error(.directoryUnavailable(message: "fetchDirectory is not stubbed"))
    }
    var organization: @Sendable () async -> AppResult<Organization> = {
      .error(.directoryUnavailable(message: "fetchOrganization is not stubbed"))
    }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Every `fetchDirectory` so far, oldest first.
  var directoryCalls: [DirectoryCall] { state.withLock { $0.directoryCalls } }

  /// Every `fetchOrganization` so far, oldest first.
  var organizationCalls: [OrganizationCall] { state.withLock { $0.organizationCalls } }

  /// Whether nothing was fetched: Mockito's `verifyNoInteractions`.
  var untouched: Bool { directoryCalls.isEmpty && organizationCalls.isEmpty }

  /// What every `fetchDirectory` answers from now on.
  func answerDirectory(_ answer: @escaping @Sendable () async -> AppResult<DirectoryFetch>) {
    state.withLock { $0.directory = answer }
  }

  /// `answerDirectory(_:)` with a fixed result.
  func answerDirectory(_ result: AppResult<DirectoryFetch>) {
    answerDirectory { result }
  }

  /// What every `fetchOrganization` answers from now on.
  func answerOrganization(_ result: AppResult<Organization>) {
    state.withLock { $0.organization = { result } }
  }

  func fetchDirectory(etag: String?, minVersion: Int64) async -> AppResult<DirectoryFetch> {
    let answer = state.withLock { state in
      state.directoryCalls.append(DirectoryCall(etag: etag, minVersion: minVersion))
      return state.directory
    }
    return await answer()
  }

  func fetchOrganization(_ orgId: String, minVersion: Int64) async -> AppResult<Organization> {
    let answer = state.withLock { state in
      state.organizationCalls.append(OrganizationCall(orgId: orgId, minVersion: minVersion))
      return state.organization
    }
    return await answer()
  }
}

/// A `DirectoryCaching` that answers `load()` as the test scripts it and records each write: the
/// Mockito mock of Android's `OrgDirectoryCache`. Unscripted, `load()` finds nothing.
final class FakeDirectoryCaching: DirectoryCaching {
  struct Store: Sendable {
    let document: VerifiedDirectoryDocument
    let etag: String?
    let fetchedAt: Int64
  }

  private struct State: Sendable {
    var loaded: CachedDirectory?
    var loads = 0
    var stores: [Store] = []
    var clears = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// What `load()` answers from now on.
  func answerLoad(_ cached: CachedDirectory?) {
    state.withLock { $0.loaded = cached }
  }

  /// How many loads were made.
  var loads: Int { state.withLock { $0.loads } }

  /// Every store so far, oldest first.
  var stores: [Store] { state.withLock { $0.stores } }

  /// How many clears were made.
  var clears: Int { state.withLock { $0.clears } }

  func load() async -> CachedDirectory? {
    state.withLock { state in
      state.loads += 1
      return state.loaded
    }
  }

  func store(_ document: VerifiedDirectoryDocument, etag: String?, fetchedAt: Int64) async {
    state.withLock {
      $0.stores.append(Store(document: document, etag: etag, fetchedAt: fetchedAt))
    }
  }

  func clear() async {
    state.withLock { $0.clears += 1 }
  }
}
