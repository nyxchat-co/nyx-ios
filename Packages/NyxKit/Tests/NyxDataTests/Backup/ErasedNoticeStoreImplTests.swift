import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData

/// `ErasedNoticeStoreImpl`. Ported from nyx-android's `ErasedNoticeStoreImplTest`.
@Suite
struct ErasedNoticeStoreImplTests {
  private let folder = TemporaryFolder("ErasedNoticeStoreImplTests")

  @Test(
    "a note is consumed once, and says which it was",
    arguments: [ErasedNotice.moved, .linkUnfinished, .linkNoSpace])
  func markIsConsumedOnce(notice: ErasedNotice) {
    let store = ErasedNoticeStoreImpl(file: folder.url.appending(path: "no_backup/phone_erased"))
    #expect(store.consume() == nil)

    store.mark(notice)

    #expect(store.consume() == notice)
    #expect(store.consume() == nil)
  }

  @Test("an empty note, as an earlier version left it, says the account moved")
  func emptyNoteIsMoved() throws {
    let file = folder.url.appending(path: "phone_erased")
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try Data().write(to: file)

    #expect(ErasedNoticeStoreImpl(file: file).consume() == .moved)
  }

  @Test("the mark outlives the store that made it, as it must outlive the wipe")
  func markSurvivesAnotherInstance() {
    let file = folder.url.appending(path: "phone_erased")
    ErasedNoticeStoreImpl(file: file).mark(.moved)

    #expect(ErasedNoticeStoreImpl(file: file).consume() == .moved)
  }

  @Test("marking twice is one note")
  func markingTwiceIsOneNote() {
    let store = ErasedNoticeStoreImpl(file: folder.url.appending(path: "phone_erased"))

    store.mark(.moved)
    store.mark(.moved)

    #expect(store.consume() == .moved)
    #expect(store.consume() == nil)
  }

  @Test("the note's file is named as Android's")
  func fileName() {
    #expect(ErasedNoticeStoreImpl.fileName == "phone_erased")
  }
}
