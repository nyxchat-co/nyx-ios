import NyxDomain
import NyxTestSupport
import Observation
import Testing

@testable import FeatureLock

extension LogInViewModelTests {
  func letQueuedWorkRun() async {
    for _ in 0..<50 { await Task.yield() }
  }

  func profile(biometricsEnabled: Bool) -> LockScreenProfile {
    LockScreenProfile(biometricsEnabled: biometricsEnabled)
  }

  func expectNoErrors(
    _ viewModel: LogInViewModel, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(errorHandler.errors.isEmpty, sourceLocation: sourceLocation)
    #expect(viewModel.error == nil, sourceLocation: sourceLocation)
  }
}
