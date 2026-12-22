import Foundation
import os

/// Tells each `URLSessionWebSocketTransport` what its task did: a session's delegate calls `opened`,
/// `closed` and `completed` with the task, and the reporter hands the call to the transport that
/// was made for it. One per session, whichever session it is: the app's pinned one
/// (`PinningDelegate`) or the one of an isolation key over Tor.
///
/// A transport is held weakly, as its owner, the socket manager, keeps it.
public final class WebSocketTaskReporter: Sendable {
  private struct WeakTransport: @unchecked Sendable {
    weak var value: URLSessionWebSocketTransport?
  }

  private let transports = OSAllocatedUnfairLock(initialState: [Int: WeakTransport]())

  public init() {}

  /// The transport over `task`, started, which this reporter reports to. `task` must be one of the
  /// session whose delegate calls this reporter.
  public func transport(over task: URLSessionWebSocketTask) -> any WebSocketTransport {
    let transport = URLSessionWebSocketTransport(task: task)
    observe(transport, taskIdentifier: transport.taskIdentifier)
    transport.start()
    return transport
  }

  func observe(_ transport: URLSessionWebSocketTransport, taskIdentifier: Int) {
    transports.withLock { $0[taskIdentifier] = WeakTransport(value: transport) }
  }

  public func opened(_ task: URLSessionTask) {
    transport(of: task)?.didOpen()
  }

  public func closed(_ task: URLSessionTask, code: Int, reason: Data?) {
    transport(of: task)?.didClose(code: code, reason: reason)
  }

  public func completed(_ task: URLSessionTask, error: (any Error)?) {
    let transport = transports.withLock { $0.removeValue(forKey: task.taskIdentifier)?.value }
    transport?.didComplete(error: error)
  }

  private func transport(of task: URLSessionTask) -> URLSessionWebSocketTransport? {
    transports.withLock { $0[task.taskIdentifier]?.value }
  }
}
