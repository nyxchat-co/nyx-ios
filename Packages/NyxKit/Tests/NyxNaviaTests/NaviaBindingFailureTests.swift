import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import Testing

@testable import NyxNavia

/// What `NaviaBinding` does with what the bindings hand it and with what they throw: the values it
/// zeroes where they are held, and the failures that are not Navia's own, which leave as a name.
@Suite
struct NaviaBindingFailureTests {
  /// A failure like the bindings' internal `rustPanic`: a `LocalizedError` whose text is Rust's,
  /// and quotes a DID.
  private struct PanicLike: LocalizedError {
    var errorDescription: String? { "panicked at key store: no key for did:peer:2.Ez6LSsecret" }
  }

  @Test("a Rust panic reaches the layers above as its type's name, not its text")
  func panicIsNamedNotQuoted() {
    let mapped = NaviaBinding.mapped(PanicLike())

    #expect(mapped is any NameOnlyError)
    #expect(throwableMessage(mapped) == "PanicLike")
    #expect(errorTypeName(mapped) == "PanicLike")
    let appError = mapped.toAppError()
    #expect(appError.message == "PanicLike")
    #expect(appError.cause == nil)
    #expect(!String(describing: mapped).contains("did:"))
    #expect(!"\(mapped)".contains("did:"))
  }

  @Test("Navia's own error and a cancellation go on as they are")
  func naviaAndCancellationAreKept() {
    let navia = DidCommError.PackingError(message: "no key for did:peer:2.Ez6LSsecret")

    let kept = NaviaBinding.mapped(navia) as? DidCommError
    #expect(kept?.caseName == "PackingError")
    #expect(kept?.message == "no key for did:peer:2.Ez6LSsecret")
    #expect(NaviaBinding.mapped(CancellationError()) is CancellationError)
  }

  @Test("the values of exported entries are zeroed where the bindings hold them")
  func exportedValuesAreZeroedInPlace() {
    // Given a value in a buffer the test owns, which a Data refers to without copying
    let count = 64
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
    defer { buffer.deallocate() }
    buffer.initializeMemory(as: UInt8.self, repeating: 0xAB)
    var entries = [
      RawEntry(
        key: "k",
        value: Data(bytesNoCopy: buffer.baseAddress!, count: count, deallocator: .none))
    ]

    // When
    NaviaBinding.wipe(&entries)

    // Then - the buffer itself reads zero, not a copy of it
    #expect(buffer.allSatisfy { $0 == 0 })
    #expect(entries[0].value == Data(count: count))
  }

  @Test("a NaviaRawEntry wipes its value in place")
  func rawEntryWipesItsValue() {
    var entry = NaviaRawEntry(key: "k", value: [UInt8](repeating: 0xCD, count: 48))

    entry.wipe()

    #expect(entry.value == [UInt8](repeating: 0, count: 48))
    #expect(entry.key == "k")
  }
}
