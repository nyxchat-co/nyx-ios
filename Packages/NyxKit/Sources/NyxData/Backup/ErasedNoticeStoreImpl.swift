import Foundation
import NyxDomain
import NyxFoundation

/// `ErasedNoticeStore` as a small marker file.
///
/// The file sits in Application Support next to the install marker, outside the folders the wipe
/// empties (`DeviceWipeImpl`), so it outlives the wipe it follows. It holds which notice it is and
/// nothing about the account; an empty one, as a version before the other notices left it, says the
/// account moved. `consume()` removes it, so Welcome says it once.
public final class ErasedNoticeStoreImpl: ErasedNoticeStore {
  /// The marker's name in Application Support.
  public static let fileName = "phone_erased"

  private let file: URL
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager
  private let log: NyxLog

  /// The marker at `file`; its folder is created when the mark is made.
  public convenience init(file: URL) {
    self.init(file: file, fileManager: .default, log: NyxLog(.backup))
  }

  init(file: URL, fileManager: FileManager, log: NyxLog) {
    self.file = file
    self.fileManager = fileManager
    self.log = log
  }

  /// Makes the note. A failure is logged by its type: a phone that cannot write the note is still
  /// erased, and Welcome only misses its line.
  public func mark(_ notice: ErasedNotice) {
    do {
      try fileManager.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      let contents = notice == .moved ? Data() : Data(notice.rawValue.utf8)
      guard fileManager.createFile(atPath: file.path, contents: contents) else {
        log.warning("Erased note not written")
        return
      }
    } catch {
      log.warning("Erased note not written: \(errorTypeName(error))")
    }
  }

  /// The notice once after `mark`, then nil.
  public func consume() -> ErasedNotice? {
    guard fileManager.fileExists(atPath: file.path) else { return nil }
    let notice = fileManager.contents(atPath: file.path)
      .flatMap { ErasedNotice(rawValue: String(decoding: $0, as: UTF8.self)) }
    do {
      try fileManager.removeItem(at: file)
    } catch {
      log.warning("Erased note not removed: \(errorTypeName(error))")
    }
    return notice ?? .moved
  }
}
