import Foundation
import NyxTestSupport
import Testing

@testable import NyxData

/// `ErasedNoticeStoreImpl`. Ported from nyx-android's `ErasedNoticeStoreImplTest`.
@Suite
struct ErasedNoticeStoreImplTests {
  private let folder = TemporaryFolder("ErasedNoticeStoreImplTests")

  @Test("a mark is consumed once")
  func markIsConsumedOnce() {
    let store = ErasedNoticeStoreImpl(file: folder.url.appending(path: "no_backup/phone_erased"))
    #expect(!store.consume())

    store.mark()

    #expect(store.consume())
    #expect(!store.consume())
  }

  @Test("the mark outlives the store that made it, as it must outlive the wipe")
  func markSurvivesAnotherInstance() {
    let file = folder.url.appending(path: "phone_erased")
    ErasedNoticeStoreImpl(file: file).mark()

    #expect(ErasedNoticeStoreImpl(file: file).consume())
  }

  @Test("marking twice is one note")
  func markingTwiceIsOneNote() {
    let store = ErasedNoticeStoreImpl(file: folder.url.appending(path: "phone_erased"))

    store.mark()
    store.mark()

    #expect(store.consume())
    #expect(!store.consume())
  }

  @Test("the note's file is named as Android's")
  func fileName() {
    #expect(ErasedNoticeStoreImpl.fileName == "phone_erased")
  }
}
