import NyxFoundation
public import NyxProtocol

/// The signed organisation directory served by the mediator (`docs/protocols/whistles.md`, "Signed
/// directory").
///
/// `OrgDirectory` and `Organization` are NyxProtocol's, beside `SignedDirectoryVerifier`, which
/// builds them.
///
/// Only documents whose signature verified against an embedded trust anchor ever leave this
/// repository. The whole list is always fetched: there is no server-side search.
public protocol OrgDirectoryRepository: Sendable {
  /// The last verified directory, served from cache; nil until the first successful load.
  ///
  /// Hot: each stream starts with the current value and then yields every change, until the
  /// caller stops iterating.
  func observeDirectory() -> AsyncStream<OrgDirectory?>

  /// Revalidates the cached directory against `GET /orgs` (ETag aware, at most every 15 minutes
  /// unless `force`) and returns the current verified document.
  func refresh(force: Bool) async -> AppResult<OrgDirectory>

  /// Re-fetches and verifies a single entry (`GET /orgs/{id}`) right before a whistle is opened.
  func getOrganization(id: String) async -> AppResult<Organization>
}

extension OrgDirectoryRepository {
  /// `refresh(force:)` without forcing it.
  public func refresh() async -> AppResult<OrgDirectory> {
    await refresh(force: false)
  }
}
