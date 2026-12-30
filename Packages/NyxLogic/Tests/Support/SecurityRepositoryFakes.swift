import NyxDomain
import NyxFoundation
import os

/// A `SecurityRepository` that answers what it is told and records what it was asked, for the use
/// case and view model tests: the counterpart of the Mockito mocks of nyx-android's tests.
public final class FakeSecurityRepository: SecurityRepository {
  /// One call the fake was asked.
  public enum Call: Sendable, Hashable {
    case updatePin(currentPin: String, newPin: String)
    case isDuressPinSet
    case setDuressPin(currentPin: String, duressPin: String)
    case clearDuressPin(currentPin: String)
    case setBiometricsEnabled(Bool)
    case setAppLockTimeoutMs(Int64)
    case getAppLockTimeoutMs
    case verifyPin(String)
    case clearExpiredLockout
    case other(String)
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var updatePinResult: Result<PinChange, any Error> = .success(.changed)
    var duressPinSet: Result<Bool, any Error> = .success(false)
    var duressChange: Result<DuressPinChange, any Error> = .success(.done)
    var appLockTimeoutMs: Result<Int64, any Error> = .success(60_000)
    var writeFailure: (any Error)?
    var verifyPin: @Sendable (String) async throws -> AuthenticationResult = { _ in
      .failure(reason: .invalidCredentials)
    }
    var pinAttemptInfo: @Sendable () -> AsyncThrowingStream<PinAttemptInfo, any Error> = {
      AsyncThrowingStream { $0.finish() }
    }
    var clearExpiredLockout: @Sendable () async throws -> Void = {}
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Every call made so far, in order.
  public var calls: [Call] { state.withLock { $0.calls } }

  /// What `updatePin(currentPin:newPin:)` answers, or throws.
  public func setUpdatePinResult(_ result: Result<PinChange, any Error>) {
    state.withLock { $0.updatePinResult = result }
  }

  /// What `isDuressPinSet()` answers, or throws.
  public func stubDuressPinSet(_ result: Result<Bool, any Error>) {
    state.withLock { $0.duressPinSet = result }
  }

  /// What `setDuressPin(currentPin:duressPin:)` and `clearDuressPin(currentPin:)` answer, or throw.
  public func stubDuressChange(_ result: Result<DuressPinChange, any Error>) {
    state.withLock { $0.duressChange = result }
  }

  /// What `getAppLockTimeoutMs()` answers, or throws.
  public func stubAppLockTimeoutMs(_ result: Result<Int64, any Error>) {
    state.withLock { $0.appLockTimeoutMs = result }
  }

  /// What every setter throws; nil to let them succeed.
  public func setWriteFailure(_ error: (any Error)?) {
    state.withLock { $0.writeFailure = error }
  }

  /// What `verifyPin(_:)` answers, or throws, for the PIN it is given; a wrong PIN by default.
  public func stubVerifyPin(
    _ answer: @escaping @Sendable (String) async throws -> AuthenticationResult
  ) {
    state.withLock { $0.verifyPin = answer }
  }

  /// The stream `getPinAttemptInfo()` returns, made afresh for each call; one that ends at once by
  /// default.
  public func stubPinAttemptInfo(
    _ stream: @escaping @Sendable () -> AsyncThrowingStream<PinAttemptInfo, any Error>
  ) {
    state.withLock { $0.pinAttemptInfo = stream }
  }

  /// What `clearExpiredLockout()` runs; nothing by default.
  public func stubClearExpiredLockout(_ body: @escaping @Sendable () async throws -> Void) {
    state.withLock { $0.clearExpiredLockout = body }
  }

  public func verifyPin(_ pin: String) async throws -> AuthenticationResult {
    let answer = state.withLock { state in
      state.calls.append(.verifyPin(pin))
      return state.verifyPin
    }
    return try await answer(pin)
  }

  public func updatePin(currentPin: String, newPin: String) async throws -> PinChange {
    try state.withLock { state in
      state.calls.append(.updatePin(currentPin: currentPin, newPin: newPin))
      return try state.updatePinResult.get()
    }
  }

  public func isDuressPinSet() async throws -> Bool {
    try state.withLock { state in
      state.calls.append(.isDuressPinSet)
      return try state.duressPinSet.get()
    }
  }

  public func setDuressPin(currentPin: String, duressPin: String) async throws -> DuressPinChange {
    try state.withLock { state in
      state.calls.append(.setDuressPin(currentPin: currentPin, duressPin: duressPin))
      return try state.duressChange.get()
    }
  }

  public func clearDuressPin(currentPin: String) async throws -> DuressPinChange {
    try state.withLock { state in
      state.calls.append(.clearDuressPin(currentPin: currentPin))
      return try state.duressChange.get()
    }
  }

  public func setBiometricsEnabled(_ enabled: Bool) async throws {
    try write(.setBiometricsEnabled(enabled))
  }

  public func isDeviceIntegrityIntact() async throws -> Bool {
    record(.other("isDeviceIntegrityIntact"))
    return true
  }

  public func isAppIntegrityIntact() async throws -> Bool {
    record(.other("isAppIntegrityIntact"))
    return true
  }

  public func getPinAttemptInfo() -> AsyncThrowingStream<PinAttemptInfo, any Error> {
    let stream = state.withLock { state in
      state.calls.append(.other("getPinAttemptInfo"))
      return state.pinAttemptInfo
    }
    return stream()
  }

  public func clearExpiredLockout() async throws {
    let body = state.withLock { state in
      state.calls.append(.clearExpiredLockout)
      return state.clearExpiredLockout
    }
    try await body()
  }

  public func getAppLockTimeoutMs() throws -> Int64 {
    try state.withLock { state in
      state.calls.append(.getAppLockTimeoutMs)
      return try state.appLockTimeoutMs.get()
    }
  }

  public func setAppLockTimeoutMs(_ timeoutMs: Int64) async throws {
    try write(.setAppLockTimeoutMs(timeoutMs))
  }

  private func record(_ call: Call) {
    state.withLock { $0.calls.append(call) }
  }

  private func write(_ call: Call) throws {
    try state.withLock { state in
      state.calls.append(call)
      if let failure = state.writeFailure { throw failure }
    }
  }
}

/// A `DeviceIntegrityRepository` whose checks the test sends with `emit(_:)`, and which records
/// what it was asked.
public final class FakeDeviceIntegrityRepository: DeviceIntegrityRepository {
  /// One call the fake was asked.
  public enum Call: Sendable, Hashable {
    case observeDeviceIntegrity
    case checkDeviceIntegrity
    case isAppUsageAllowed
    case acknowledgeRisk(DeviceIntegrity.Finding)
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var usageAllowed: [Bool] = [true]
    var acknowledged: Set<DeviceIntegrity.Finding> = []
    var failure: (any Error)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let integrities: AsyncStream<DeviceIntegrity>
  private let continuation: AsyncStream<DeviceIntegrity>.Continuation

  public init() {
    (integrities, continuation) = AsyncStream.makeStream(of: DeviceIntegrity.self)
  }

  /// Every call made so far, in order.
  public var calls: [Call] { state.withLock { $0.calls } }

  /// Sends `integrity` to the stream `observeDeviceIntegrity()` returned.
  public func emit(_ integrity: DeviceIntegrity) {
    continuation.yield(integrity)
  }

  /// Ends the stream `observeDeviceIntegrity()` returned.
  public func finish() {
    continuation.finish()
  }

  /// What `isAppUsageAllowed()` answers, one per call; the last answer repeats.
  public func setUsageAllowed(_ answers: Bool...) {
    state.withLock { $0.usageAllowed = answers }
  }

  /// What `checkDeviceIntegrity()` and `acknowledgeRisk(_:)` throw; nil to let them succeed.
  public func setFailure(_ error: (any Error)?) {
    state.withLock { $0.failure = error }
  }

  public func observeDeviceIntegrity() -> AsyncStream<DeviceIntegrity> {
    state.withLock { $0.calls.append(.observeDeviceIntegrity) }
    return integrities
  }

  public func checkDeviceIntegrity() async throws {
    try call(.checkDeviceIntegrity)
  }

  public func isAppUsageAllowed() -> Bool {
    state.withLock { state in
      state.calls.append(.isAppUsageAllowed)
      return state.usageAllowed.count > 1
        ? state.usageAllowed.removeFirst() : state.usageAllowed.first ?? true
    }
  }

  /// The findings `acknowledgeRisk(_:)` stored.
  public func acknowledgedFindings() -> Set<DeviceIntegrity.Finding> {
    state.withLock { $0.acknowledged }
  }

  public func acknowledgeRisk(_ finding: DeviceIntegrity.Finding) throws {
    try call(.acknowledgeRisk(finding))
    state.withLock { _ = $0.acknowledged.insert(finding) }
  }

  private func call(_ call: Call) throws {
    try state.withLock { state in
      state.calls.append(call)
      if let failure = state.failure { throw failure }
    }
  }
}

/// A `BiometricsRepository` that answers what it is told.
public final class FakeBiometricsRepository: BiometricsRepository {
  private struct State: Sendable {
    var available = false
    var canEnroll = false
    var failure: (any Error)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(available: Bool = false, canEnroll: Bool = false) {
    state.withLock { state in
      state.available = available
      state.canEnroll = canEnroll
    }
  }

  /// What every call throws; nil to let them answer.
  public func setFailure(_ error: (any Error)?) {
    state.withLock { $0.failure = error }
  }

  public func isBiometricAvailable() async throws -> Bool {
    try answer { $0.available }
  }

  public func isBiometricEnrolled() async throws -> Bool {
    try answer { $0.available }
  }

  public func canEnrollBiometric() async throws -> Bool {
    try answer { $0.canEnroll }
  }

  public func launchBiometricEnrollment() async throws -> Bool {
    try answer { $0.canEnroll }
  }

  public func getBiometricStatusMessage() async throws -> String {
    try answer {
      $0.available ? "Biometric authentication is available" : "Biometric status unknown"
    }
  }

  private func answer<T: Sendable>(_ read: @Sendable (State) -> T) throws -> T {
    try state.withLock { state in
      if let failure = state.failure { throw failure }
      return read(state)
    }
  }
}
