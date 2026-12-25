import Foundation
import NyxPush
import NyxTor
import NyxWake

/// The wake log of the maximum anonymity mode: what a closed app reads before any PIN.
extension AppContainer {
  /// The wake keys, the log cursor and the pending hits, in a file a launch on a locked phone can
  /// read after the first unlock.
  public var wakeTagStore: WakeTagStore {
    single { WakeTagStore(directory: platform.applicationSupportDirectory) }
  }

  /// The public wake log over Tor, on the isolation key `nyx-wake`.
  var wakeLogClient: TorWakeLogClient {
    single {
      TorWakeLogClient(
        torHttp: torHttp, onionHosts: platform.onionHosts, pow: UniffiPowSolver())
    }
  }

  var wakeHits: WakeHits { WakeHits(store: wakeTagStore, notifier: incomingNotifier) }

  /// One read of the log: Tor, the log, the notification. It builds no database, Navia or key.
  var wakeLogPass: WakeLogPass {
    single {
      WakeLogPass(
        tor: torController, reader: wakeLogClient, hits: wakeHits, store: wakeTagStore)
    }
  }

  public var wakeRefreshScheduler: WakeRefreshScheduler { WakeRefreshScheduler() }

  /// The launch handler of the refresh task.
  public var wakeRefreshWorker: WakeRefreshWorker {
    single {
      let notifier = incomingNotifier
      return WakeRefreshWorker(
        pass: wakeLogPass, scheduler: wakeRefreshScheduler, store: wakeTagStore,
        settle: { await notifier.idle() })
    }
  }
}

extension AppContainer {
  /// Asks the system for a refresh task when a wake key is registered; with none, a request left
  /// from before is taken back. One is left as it is while the store cannot be read.
  func scheduleWakeRefresh() {
    guard let state = wakeTagStore.stored() else { return }
    if state.slots.isEmpty {
      wakeRefreshScheduler.cancel()
    } else {
      wakeRefreshScheduler.schedule()
    }
  }
}
