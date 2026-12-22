@preconcurrency import Navia
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

@Suite(.serialized)
struct DiagTests {
  @Test(
    "a bucket is the log2 of the value, to 40",
    arguments: [
      (0, 0), (1, 1), (2, 2), (3, 2), (4, 3), (1_023, 10), (1_024, 11), (Int.max, 40), (-5, 0),
    ])
  func bucketIsTheLogOfTheValue(value: Int, bucket: Int) {
    #expect(Diag.bucket(value) == bucket)
  }

  @Test("an event holds each value to 0...65535 and keeps the keys in order")
  func eventHoldsValuesToTheTable() {
    let recorder = DiagRecorder()

    Diag.event(.wsClose, (.close, 70_000), (.by, -3))

    #expect(recorder.values(of: .wsClose) == [[65_535, 0]])
  }

  @Test(
    "a navia failure is numbered by its variant, as nyx-android numbers it",
    arguments: [
      (DidCommError.DatabaseError(message: "m") as any Error, 1),
      (DidCommError.NotRoutable(message: "m") as any Error, 5),
      (DidCommError.UnpackingError(message: "m") as any Error, 10),
      (RatchetError.BadMac(message: "m") as any Error, 20),
      (RatchetError.NonContributoryKey(message: "m") as any Error, 29),
      (CancellationError() as any Error, 0),
    ])
  func naviaFailureNumbers(failure: any Error, number: Int) {
    #expect(Diag.naviaErr(failure) == number)
  }

  @Test("a NACK code is numbered by its place in the protocol's list")
  func nackNumbers() {
    #expect(Diag.nack(.invalid) == 0)
    #expect(Diag.nack(.paymentRequired) == 9)
    #expect(Diag.nack(.unavailable) == 10)
  }
}
