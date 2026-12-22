import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// The main device's side of the optional history transfer (navia's `docs/protocol.md`, 7.7,
/// "Linking, in order"): the existing LAN transfer with this device as the sender. The linked
/// device asks for it over the link pair (`ask` with `history`), and the answer carries the QR text
/// that the camera would have carried, so no digits are compared. It serves one device at a time.
public actor HistoryServer {
  private let sessions: any TransferSessions
  private let archive: any LinkArchive
  private let directory: DeviceDirectory
  private let log = NyxLog(.chat)
  private var serving = false

  public init(
    sessions: any TransferSessions, archive: any LinkArchive, directory: DeviceDirectory
  ) {
    self.sessions = sessions
    self.archive = archive
    self.directory = directory
  }

  /// The QR text for the linked device to dial, or nil when this is not the main device, one
  /// transfer is running, or there is no LAN to listen on.
  public func open() async -> String? {
    guard (try? await directory.isMain()) == true, !serving else { return nil }
    serving = true
    let sender = sessions.newSender(skipSas: true)
    let qr: String
    do {
      qr = try await sender.open()
    } catch {
      sender.cancel()
      serving = false
      return nil
    }
    Task { await serve(sender) }
    return qr
  }

  private func serve(_ sender: any TransferSender) async {
    do {
      let link = try await sender.awaitChannel()
      defer { link.key.wipe() }
      _ = await archive.createHistory(output: link.stream, key: link.key)
      _ = await sender.awaitImported(timeout: TransferTiming.importAck)
    } catch is CancellationError {
    } catch is DeviceTransferException {
      log.debug("The history transfer ended early")
    } catch {
      log.warning("The history transfer failed: \(errorTypeName(error))")
    }
    sender.cancel()
    serving = false
  }
}

/// The linked device's side: asks the main device for the history, dials the code it answers and
/// files what arrives. The device needs to be on the same private network as the main device;
/// elsewhere it keeps its contacts and no history.
public struct FetchHistoryUseCase: HistoryFetcher {
  private let requests: any MainDeviceAsking
  private let sessions: any TransferSessions
  private let archive: any LinkArchive

  public init(
    requests: any MainDeviceAsking, sessions: any TransferSessions, archive: any LinkArchive
  ) {
    self.requests = requests
    self.sessions = sessions
    self.archive = archive
  }

  public func fetch() async -> HistoryFetchOutcome {
    let qr: String
    switch await requests.ask(Ask.history, args: JSONObject(), timeout: RootRequests.timeout) {
    case .done(let result):
      guard let text = result.optNonEmptyString("qr") else { return .failed }
      qr = text
    case .noMainDevice: return .noMainDevice
    case .timedOut: return .mainAway
    case .failed: return .notOnNetwork
    }
    let receiver = sessions.newReceiver(skipSas: true)
    do {
      try await receiver.connect(qr: qr)
      let link = try await receiver.awaitChannel()
      defer { link.key.wipe() }
      guard case .success = await archive.restoreHistory(input: link.stream, key: link.key) else {
        receiver.cancel()
        return .failed
      }
      try await receiver.sendImported()
      return .done
    } catch is CancellationError {
      receiver.cancel()
      return .failed
    } catch let error as DeviceTransferException {
      receiver.cancel()
      switch error.failure {
      case .unreachable, .invalidQr: return .notOnNetwork
      default: return .failed
      }
    } catch {
      receiver.cancel()
      return .failed
    }
  }
}
