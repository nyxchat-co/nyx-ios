import NyxFoundation
import Testing

@testable import NyxDomain

/// `AppLockTimeout`, ported from nyx-android's `AppLockTimeoutTest`.
///
/// The fallback behaviour is the security-relevant part. A persisted value this build does not
/// recognise (written by an older build, left behind by a shortened list, or planted in a tampered
/// preferences item) must never be read as "keep the session unlocked for longer".
struct AppLockTimeoutTests {
  @Test("should map each known millisecond value back to its rung")
  func knownValues() {
    for timeout in AppLockTimeout.allCases {
      #expect(AppLockTimeout.fromMillisOrDefault(timeout.millis) == timeout)
    }
  }

  @Test("should fall back to one minute for an unrecognised value")
  func unknownValue() {
    // Given a value no rung matches, e.g. written by a build with a different list
    let unknown: Int64 = 42_000

    // Then
    #expect(AppLockTimeout.fromMillisOrDefault(unknown) == .oneMinute)
  }

  @Test("should fall back to one minute rather than the longest rung for a tampered value")
  func tamperedValue() {
    // Given a preferences item edited to claim a very long window
    let tampered = Int64.max

    // Then the fallback must not honour it: failing to the longest rung would let an attacker
    // with write access to the preferences disable the app lock outright.
    let result = AppLockTimeout.fromMillisOrDefault(tampered)
    #expect(result == .oneMinute)
    #expect(result.millis < AppLockTimeout.fifteenMinutes.millis)
  }

  @Test("should fall back to one minute for zero and negative values")
  func zeroAndNegative() {
    #expect(AppLockTimeout.fromMillisOrDefault(0) == .oneMinute)
    #expect(AppLockTimeout.fromMillisOrDefault(-1) == .oneMinute)
  }

  @Test("should keep DEFAULT in step with the shipped constant")
  func defaultMatchesConstant() {
    // The constant is what applies before the user ever opens Settings; if the two drift, the
    // Settings row shows a timeout the app is not actually enforcing.
    #expect(
      AppLockTimeout.defaultTimeout.millis
        == AppConstants.Security.appLockTimeout.components.seconds * 1_000)
    #expect(AppLockTimeout.defaultTimeout == .oneMinute)
  }

  @Test("should list the rungs shortest to longest")
  func sortedRungs() {
    // The picker renders the cases in declaration order; unsorted rungs would read as a bug.
    let millis = AppLockTimeout.allCases.map(\.millis)
    #expect(millis == millis.sorted())
  }

  @Test("keeps the Kotlin names and Android's values")
  func namesAndValues() {
    #expect(
      AppLockTimeout.allCases.map(\.rawValue) == [
        "THIRTY_SECONDS", "ONE_MINUTE", "FIVE_MINUTES", "FIFTEEN_MINUTES",
      ])
    #expect(AppLockTimeout.allCases.map(\.millis) == [30_000, 60_000, 300_000, 900_000])
  }
}
