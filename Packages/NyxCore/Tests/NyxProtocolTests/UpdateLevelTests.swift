import Testing

@testable import NyxProtocol

struct UpdateLevelTests {
  @Test(
    "reads the strongest threshold the build is under",
    arguments: [
      (
        build: 10 as Int64, min: 0 as Int64, recommended: 0 as Int64, latest: 0 as Int64,
        UpdateLevel.none
      ),
      (build: 10, min: 11, recommended: 0, latest: 0, .required),
      (build: 10, min: 11, recommended: 12, latest: 13, .required),
      (build: 10, min: 0, recommended: 11, latest: 11, .urgent),
      (build: 10, min: 0, recommended: 11, latest: 0, .urgent),
      (build: 10, min: 0, recommended: 0, latest: 11, .available),
      (build: 10, min: 10, recommended: 10, latest: 10, .none),
      (build: 10, min: 0, recommended: 10, latest: 11, .available),
      (build: 10, min: 12, recommended: 11, latest: 13, .required),
    ])
  func level(build: Int64, min: Int64, recommended: Int64, latest: Int64, expected: UpdateLevel) {
    #expect(
      UpdateLevel.of(build: build, min: min, recommended: recommended, latest: latest) == expected)
  }

  @Test(
    "builds the soft notice a session asks, never one while an update is required",
    arguments: [
      (min: 0 as Int64, recommended: 0 as Int64, latest: 0 as Int64, expected: nil as SoftUpdate?),
      (min: 0, recommended: 0, latest: 12, expected: SoftUpdate(isUrgent: false, build: 12)),
      (min: 0, recommended: 11, latest: 12, expected: SoftUpdate(isUrgent: true, build: 12)),
      (min: 0, recommended: 11, latest: 0, expected: SoftUpdate(isUrgent: true, build: 11)),
      (min: 11, recommended: 11, latest: 12, expected: nil),
    ])
  func softUpdate(min: Int64, recommended: Int64, latest: Int64, expected: SoftUpdate?) {
    let session = MediatorSession(
      nonce: "n", features: [], minClient: min, recommendedClient: recommended, latestClient: latest
    )

    #expect(SoftUpdate(session: session, buildNumber: 10) == expected)
  }
}
