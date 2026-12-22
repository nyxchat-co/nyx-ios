import Foundation
import NyxFoundation
import NyxL10n
import os

/// A share the app claimed from the inbox: the text and the staged files, which are the app's now
/// until it calls `ShareInbox.finish(_:)`.
public struct StagedShare: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// One staged file.
  public struct Item: Sendable, Equatable {
    /// The file, inside the claimed batch.
    public var file: URL
    public var route: ShareManifest.Route
    public var name: String?
    public var mediaType: String?
  }

  public var text: String?
  public var items: [Item]
  /// The claimed batch's directory, which `ShareInbox.finish(_:)` removes.
  let batch: URL

  /// Counts only: neither a name nor the text may reach a log.
  public var description: String {
    "StagedShare(items=\(items.count), hasText=\(text != nil))"
  }

  public var debugDescription: String { description }
}

/// Why a file could not be staged. No case carries a path or a name.
public enum ShareInboxError: Error, Sendable, Equatable {
  /// The source is no regular file (a directory, a link) or cannot be read.
  case notAFile
  /// The source lies inside the inbox's own directory.
  case insideInbox
  /// The file is larger than its route allows.
  case tooLarge
  /// The batch already holds `ShareLimits.maxItems` files.
  case tooMany
  /// The file system refused.
  case unavailable
}

/// The hand-over from the share extension to the app: a directory in the app group that holds at
/// most one share at a time, which the app takes once.
///
/// ```
/// share/staging/<batch>   the extension is copying into it
/// share/inbox/<batch>     a complete share, waiting for the app
/// share/claiming/<batch>  the app took it
/// ```
///
/// A batch is `<epoch milliseconds>-<uuid>`. It becomes visible to the app only by the rename from
/// `staging` into `inbox`, which happens after its manifest is written, so a half written batch is
/// never claimed; the app takes it only by the rename from `inbox` into `claiming`, so two claims
/// never share a batch. One batch waits at most: a newer one replaces it. A batch older than
/// `timeToLive` is never claimed and is deleted.
///
/// Neither process reads a key, a row or the content of a file here. The `share` directory and
/// everything in it have `FileProtectionType.complete`, and `share` is excluded from backups; the
/// base directory around it, which the push state shares, is left with the container's default
/// protection. No name, path or
/// text reaches a log.
public final class ShareInbox: Sendable {
  /// How long a staged share can be claimed, by the wall clock, which both processes share.
  public static let timeToLive: Duration = .seconds(600)

  /// How far ahead of now a batch's time may be before it counts as expired: the wall clock can be
  /// set back.
  public static let futureAllowance: Duration = .seconds(60)

  /// The protection of the directories and files.
  public static let fileProtection = FileProtectionType.complete

  /// The attributes that ask for `fileProtection`. File protection is iOS's: macOS, where this
  /// module's tests also run, refuses the key, so it asks for nothing there.
  static var protectionAttributes: [FileAttributeKey: Any] {
    #if os(iOS)
      [.protectionKey: fileProtection]
    #else
      [:]
    #endif
  }

  private static let shareDirectory = "share"
  private static let manifestFile = "manifest.json"

  private let base: URL
  private let share: URL
  private let clock: any NyxClock
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager

  /// The inbox under `baseDirectory`: `baseDirectory/share/...`.
  public init(
    baseDirectory: URL, clock: any NyxClock = SystemClock(), fileManager: FileManager = .default
  ) {
    base = baseDirectory
    share = baseDirectory.appending(path: Self.shareDirectory, directoryHint: .isDirectory)
    self.clock = clock
    self.fileManager = fileManager
  }

  /// The inbox of the app and the extension, under the app group's `Library/Application Support`,
  /// or nil when the process has no app group container.
  public static func appGroup(clock: any NyxClock = SystemClock()) -> ShareInbox? {
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: Localizer.appGroup)
    else { return nil }
    return ShareInbox(
      baseDirectory: container.appending(
        path: "Library/Application Support", directoryHint: .isDirectory),
      clock: clock)
  }

  private var staging: URL { share.appending(path: "staging", directoryHint: .isDirectory) }
  private var inbox: URL { share.appending(path: "inbox", directoryHint: .isDirectory) }
  private var claiming: URL { share.appending(path: "claiming", directoryHint: .isDirectory) }

  // MARK: - The extension's side

  /// A batch being filled: the extension adds each file where its provider hands it over, then
  /// commits.
  public final class Batch: Sendable {
    private struct State {
      var items: [ShareManifest.Item] = []
      var isFinished = false
    }

    fileprivate let directory: URL
    private let inbox: ShareInbox
    private let state = OSAllocatedUnfairLock(initialState: State())

    fileprivate init(directory: URL, inbox: ShareInbox) {
      self.directory = directory
      self.inbox = inbox
    }

    /// Copies `source`, which stays its owner's, into the batch under a name of the batch's own:
    /// `<index>.<extension of source>`.
    ///
    /// - Throws: `ShareInboxError`; the batch stays usable and the file is not in it.
    public func add(
      file source: URL, route: ShareManifest.Route, name: String?, mediaType: String?
    ) throws {
      try inbox.checkSource(source, route: route)
      let reserved = try state.withLock { state -> Int in
        guard !state.isFinished else { throw ShareInboxError.unavailable }
        guard state.items.count < ShareLimits.maxItems else { throw ShareInboxError.tooMany }
        state.items.append(
          ShareManifest.Item(file: "", route: route, name: name, mediaType: mediaType))
        return state.items.count - 1
      }
      let file = Self.fileName(index: reserved, pathExtension: source.pathExtension)
      do {
        try inbox.copy(
          source, to: directory.appending(path: file, directoryHint: .notDirectory),
          route: route)
      } catch {
        state.withLock { $0.items[reserved].file = "" }
        throw error
      }
      state.withLock { $0.items[reserved].file = file }
    }

    /// Writes the manifest with `text`, removes every other batch and publishes this one to the
    /// app. A batch with neither text nor file is deleted instead.
    ///
    /// - Returns: whether the share was published.
    /// - Throws: `ShareInboxError.unavailable` when the file system refused; the batch is gone.
    @discardableResult
    public func commit(text: String?) throws -> Bool {
      let items = state.withLock { state -> [ShareManifest.Item] in
        state.isFinished = true
        return state.items.filter { !$0.file.isEmpty }
      }
      guard !items.isEmpty || text != nil else {
        abort()
        return false
      }
      do {
        try inbox.publish(directory, manifest: ShareManifest(text: text, items: items))
      } catch {
        abort()
        throw ShareInboxError.unavailable
      }
      return true
    }

    /// Deletes the batch.
    public func abort() {
      state.withLock { $0.isFinished = true }
      try? inbox.fileManager.removeItem(at: directory)
    }

    /// An extension of letters and digits, at most 16 of them, or none: the name is made up here,
    /// never taken from the sender.
    private static func fileName(index: Int, pathExtension: String) -> String {
      let kept = pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
      let suffix = String(kept.prefix(16))
      return suffix.isEmpty ? "\(index)" : "\(index).\(suffix)"
    }
  }

  /// A new batch, in `staging`.
  ///
  /// - Throws: `ShareInboxError.unavailable` when the directory cannot be made.
  public func beginBatch() throws -> Batch {
    let name = "\(clock.currentTimeMillis)-\(UUID().uuidString.lowercased())"
    let directory = staging.appending(path: name, directoryHint: .isDirectory)
    do {
      try prepareShareDirectory()
      try makeDirectory(staging)
      try makeDirectory(directory)
    } catch {
      throw ShareInboxError.unavailable
    }
    return Batch(directory: directory, inbox: self)
  }

  /// One file of `stage(text:files:)`.
  public struct Source: Sendable {
    public var file: URL
    public var route: ShareManifest.Route
    public var name: String?
    public var mediaType: String?

    public init(
      file: URL, route: ShareManifest.Route, name: String? = nil, mediaType: String? = nil
    ) {
      self.file = file
      self.route = route
      self.name = name
      self.mediaType = mediaType
    }
  }

  /// Stages a whole share at once: what `beginBatch()`, `add` and `commit(text:)` do one file at
  /// a time. For a caller that has every file already, such as the app's UI test seeding.
  ///
  /// - Throws: `ShareInboxError`; nothing is published.
  @discardableResult
  public func stage(text: String?, files: [Source]) throws -> Bool {
    let batch = try beginBatch()
    do {
      for source in files {
        try batch.add(
          file: source.file, route: source.route, name: source.name, mediaType: source.mediaType)
      }
      return try batch.commit(text: text)
    } catch {
      batch.abort()
      throw error
    }
  }

  // MARK: - The app's side

  /// Takes the newest share that is still fresh, once: moves its batch into `claiming`, checks its
  /// manifest and every file, and returns it. Every other batch is deleted. Nil when none waits,
  /// the waiting one is expired, or what it holds is not a valid share (deleted too).
  ///
  /// Reads the manifest, never a file's content.
  public func claim() -> StagedShare? {
    let batches = entries(in: inbox)
    guard let newest = batches.max(by: { $0.time < $1.time }) else {
      removeAll(in: claiming)
      return nil
    }
    for other in batches where other.url != newest.url {
      try? fileManager.removeItem(at: other.url)
    }
    removeAll(in: claiming)
    guard isFresh(time: newest.time) else {
      try? fileManager.removeItem(at: newest.url)
      return nil
    }
    let target = claiming.appending(path: newest.name, directoryHint: .isDirectory)
    do {
      try makeDirectory(claiming)
      try fileManager.moveItem(at: newest.url, to: target)
    } catch {
      try? fileManager.removeItem(at: newest.url)
      return nil
    }
    guard let share = validated(batch: target) else {
      try? fileManager.removeItem(at: target)
      return nil
    }
    return share
  }

  /// Whether a share waits that `claim()` would still take.
  public var holdsFresh: Bool {
    entries(in: inbox).contains { isFresh(time: $0.time) }
  }

  /// Removes the claimed batch: the app is done with it, whether or not it took every file.
  public func finish(_ share: StagedShare) {
    try? fileManager.removeItem(at: share.batch)
  }

  /// Gives a claimed batch back to `inbox`, under its own name and so its own age, for the app to
  /// claim again: the share could not be placed because the session was locked. A batch that is
  /// gone, as after `discardAll()`, stays gone.
  public func release(_ share: StagedShare) {
    guard fileManager.fileExists(atPath: share.batch.path) else { return }
    do {
      try makeDirectory(inbox)
      try fileManager.moveItem(
        at: share.batch,
        to: inbox.appending(path: share.batch.lastPathComponent, directoryHint: .isDirectory))
    } catch {
      try? fileManager.removeItem(at: share.batch)
    }
  }

  /// Removes what no one can claim any more: expired and unnamed batches in `inbox` and
  /// `staging`, and the leftovers of an app claim in `claiming`, none of which can be in flight at
  /// a process start. Reads no file.
  public func purgeExpired() {
    for entry in entries(in: inbox) where !isFresh(time: entry.time) {
      try? fileManager.removeItem(at: entry.url)
    }
    for entry in entries(in: staging) where !isFresh(time: entry.time) {
      try? fileManager.removeItem(at: entry.url)
    }
    removeUnnamed(in: inbox)
    removeUnnamed(in: staging)
    removeAll(in: claiming)
  }

  /// Removes every batch: a logout, a device that is not set up. Reads no file.
  public func discardAll() {
    try? fileManager.removeItem(at: share)
  }

  // MARK: - Batches

  private struct Entry {
    let url: URL
    let name: String
    /// Milliseconds since 1970 that the name carries.
    let time: Int64
  }

  /// The batches of `directory` whose names carry a time.
  private func entries(in directory: URL) -> [Entry] {
    let urls =
      (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return urls.compactMap { url in
      guard let time = Self.time(ofBatch: url.lastPathComponent) else { return nil }
      return Entry(url: url, name: url.lastPathComponent, time: time)
    }
  }

  private func removeUnnamed(in directory: URL) {
    let urls =
      (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for url in urls where Self.time(ofBatch: url.lastPathComponent) == nil {
      try? fileManager.removeItem(at: url)
    }
  }

  private func removeAll(in directory: URL) {
    let urls =
      (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for url in urls { try? fileManager.removeItem(at: url) }
  }

  /// The time in the name `<milliseconds>-<uuid>`; nil for any other name.
  static func time(ofBatch name: String) -> Int64? {
    let parts = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count <= 15, parts[0].allSatisfy(\.isASCIIDigit),
      UUID(uuidString: String(parts[1])) != nil
    else { return nil }
    return Int64(parts[0])
  }

  /// Whether a batch made at `time` can still be claimed: no older than `timeToLive`, and no more
  /// than `futureAllowance` ahead of now.
  private func isFresh(time: Int64) -> Bool {
    let age = clock.currentTimeMillis - time
    return age <= Self.timeToLive.wholeMilliseconds
      && -age <= Self.futureAllowance.wholeMilliseconds
  }

  /// The share `batch` holds, or nil when its manifest or a file breaks a rule.
  private func validated(batch: URL) -> StagedShare? {
    let manifestURL = batch.appending(path: Self.manifestFile, directoryHint: .notDirectory)
    guard let manifestAttributes = try? fileManager.attributesOfItem(atPath: manifestURL.path),
      manifestAttributes[.type] as? FileAttributeType == .typeRegular,
      let size = (manifestAttributes[.size] as? NSNumber)?.intValue,
      size <= ShareLimits.maxManifestBytes,
      let data = try? Data(contentsOf: manifestURL),
      let manifest = try? JSONDecoder().decode(ShareManifest.self, from: data),
      manifest.version == ShareManifest.currentVersion,
      manifest.items.count <= ShareLimits.maxItems,
      (manifest.text?.utf16.count ?? 0) <= ShareLimits.maxTextCharacters
    else { return nil }
    var items: [StagedShare.Item] = []
    for item in manifest.items {
      guard Self.isSingleComponent(item.file), item.file != Self.manifestFile,
        (item.name?.count ?? 0) <= ShareLimits.maxNameCharacters
      else { return nil }
      let file = batch.appending(path: item.file, directoryHint: .notDirectory)
      guard let attributes = try? fileManager.attributesOfItem(atPath: file.path),
        attributes[.type] as? FileAttributeType == .typeRegular,
        let bytes = (attributes[.size] as? NSNumber)?.int64Value,
        bytes <= Self.cap(of: item.route)
      else { return nil }
      items.append(
        StagedShare.Item(
          file: file, route: item.route, name: item.name, mediaType: item.mediaType))
    }
    guard !items.isEmpty || manifest.text != nil else { return nil }
    return StagedShare(text: manifest.text, items: items, batch: batch)
  }

  /// Whether `name` is one path component the extension could have made: no separator, no `..`,
  /// no leading dot.
  static func isSingleComponent(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 64 && !name.hasPrefix(".") && !name.contains("/")
      && !name.contains("\0") && !name.contains("\\")
  }

  private static func cap(of route: ShareManifest.Route) -> Int64 {
    switch route {
    case .media: ShareLimits.maxMediaBytes
    case .document: ShareLimits.maxDocumentBytes
    }
  }

  // MARK: - Files

  /// Refuses a source that is no regular file, lies inside the inbox's own directory, or is over
  /// its route's cap.
  fileprivate func checkSource(_ source: URL, route: ShareManifest.Route) throws {
    guard source.isFileURL,
      let attributes = try? fileManager.attributesOfItem(atPath: source.path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let bytes = (attributes[.size] as? NSNumber)?.int64Value
    else { throw ShareInboxError.notAFile }
    let resolved = source.resolvingSymlinksInPath().standardizedFileURL.path
    let own = share.resolvingSymlinksInPath().standardizedFileURL.path
    guard resolved != own, !resolved.hasPrefix(own + "/") else { throw ShareInboxError.insideInbox }
    guard bytes <= Self.cap(of: route) else { throw ShareInboxError.tooLarge }
  }

  fileprivate func copy(_ source: URL, to target: URL, route: ShareManifest.Route) throws {
    do {
      try fileManager.copyItem(at: source, to: target)
      try fileManager.setAttributes(Self.protectionAttributes, ofItemAtPath: target.path)
    } catch {
      try? fileManager.removeItem(at: target)
      throw ShareInboxError.unavailable
    }
    // The source may have grown between the check and the copy
    let bytes = (try? fileManager.attributesOfItem(atPath: target.path))?[.size] as? NSNumber
    guard let bytes, bytes.int64Value <= Self.cap(of: route) else {
      try? fileManager.removeItem(at: target)
      throw ShareInboxError.tooLarge
    }
  }

  /// Writes the manifest last, removes every other batch and moves `directory` into `inbox`.
  fileprivate func publish(_ directory: URL, manifest: ShareManifest) throws {
    let data = try JSONEncoder().encode(manifest)
    let manifestURL = directory.appending(path: Self.manifestFile, directoryHint: .notDirectory)
    guard
      fileManager.createFile(
        atPath: manifestURL.path, contents: data, attributes: Self.protectionAttributes)
    else { throw ShareInboxError.unavailable }
    // A newer share replaces the older: the batches of `inbox` and the other, unfinished ones of
    // `staging`. `claiming` is the app's own.
    removeAll(in: inbox)
    // By name: a listing may spell the directory's path another way, as macOS lists `/private/var`
    // for `/var`
    for other in entries(in: staging) where other.name != directory.lastPathComponent {
      try? fileManager.removeItem(at: other.url)
    }
    try makeDirectory(inbox)
    try fileManager.moveItem(
      at: directory,
      to: inbox.appending(path: directory.lastPathComponent, directoryHint: .isDirectory))
  }

  /// Makes `share` with its protection and backup exclusion. The base directory is made first and
  /// without a protection of its own: it is the app group's Application Support, which the push
  /// state lives in too, and a directory made with intermediates gives each one it creates the
  /// attributes, so a `.complete` base would lock the push extension out while the phone is locked.
  private func prepareShareDirectory() throws {
    try fileManager.createDirectory(
      at: base, withIntermediateDirectories: true, attributes: nil)
    if !fileManager.fileExists(atPath: share.path) {
      try fileManager.createDirectory(
        at: share, withIntermediateDirectories: false, attributes: Self.protectionAttributes)
    }
    try share.excludeFromBackup()
  }

  private func makeDirectory(_ directory: URL) throws {
    try fileManager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: Self.protectionAttributes)
  }
}

extension Character {
  fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
