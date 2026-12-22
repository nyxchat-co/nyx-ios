import Foundation
import NyxData
import NyxDomain
import NyxNetwork
import NyxTor
import UIKit

/// The diagnostic log of the app and its one report.
extension AppContainer {
  /// The log. Its table is the session's, so it writes only once a PIN has opened the session.
  public var diagLog: DiagLog {
    single {
      DiagLog(
        store: { [unowned self] in isSessionOpened ? session().diagEventStore : nil },
        slotDirectory: platform.applicationSupportDirectory)
    }
  }

  var metricKitDiag: MetricKitDiag {
    single { MetricKitDiag(log: diagLog) }
  }

  /// The report: sealed and sent only by the button of Settings, About, Send diagnostics.
  var diagnosticsRepository: DiagReporter {
    single {
      DiagReporter(
        log: diagLog,
        transport: TorDiagTransport(
          tor: torController, torHttp: torHttp, onionHosts: platform.onionHosts,
          bridges: torBridges, pow: UniffiPowSolver()),
        directory: platform.applicationSupportDirectory,
        header: { [unowned self] in
          let info = Bundle.main.infoDictionary
          return (
            build: (info?["CFBundleVersion"] as? String).flatMap { UInt32($0) } ?? 0,
            os: UInt16(ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
            level: UInt8(
              PrivacyLevel.allCases.firstIndex(of: mediatorRouteRepository.privacyLevel) ?? 0)
          )
        })
    }
  }
}
