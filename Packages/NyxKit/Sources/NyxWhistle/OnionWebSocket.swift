import Foundation
import NyxFoundation
import NyxNetwork
import NyxTor
import os

/// A `URLSessionWebSocketTask` of a `TorSession`, as a `WhistleSocket`. It has no read timeout (the
/// mediator pings every 20 s and drops a socket silent for 50 s) and pings on its own.
///
/// It keeps its `TorSession` alive for as long as it runs. A failed read, a failed ping or a failed
/// write ends it with one `closed` event.
final class OnionWebSocket: WhistleSocket, @unchecked Sendable {
  let events: AsyncStream<WhistleSocketEvent>

  private let task: URLSessionWebSocketTask
  private let session: TorSession
  private let pingInterval: Duration
  private let continuation: AsyncStream<WhistleSocketEvent>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())

  private struct State {
    var ended = false
    var lastSend: AsyncOneShot<Void>?
    var loops: [Task<Void, Never>] = []
  }

  init(task: URLSessionWebSocketTask, session: TorSession, pingInterval: Duration) {
    self.task = task
    self.session = session
    self.pingInterval = pingInterval
    (events, continuation) = AsyncStream.makeStream(of: WhistleSocketEvent.self)
    task.maximumMessageSize = AppConstants.WebSocket.maxInboundFrameBytes
  }

  var upgradeDate: Date? {
    (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate)
  }

  /// Resumes the task and starts reading and pinging.
  func start() {
    task.resume()
    let read = Task<Void, Never> { [weak self] in await self?.readLoop() }
    let ping = Task<Void, Never> { [weak self] in await self?.pingLoop() }
    let keep = state.withLock { state in
      if state.ended { return false }
      state.loops = [read, ping]
      return true
    }
    if !keep {
      read.cancel()
      ping.cancel()
    }
  }

  func send(_ text: String) -> Bool {
    let done = AsyncOneShot<Void>()
    let accepted = state.withLock { state in
      if state.ended { return false }
      state.lastSend = done
      return true
    }
    guard accepted else { return false }
    task.send(.string(text)) { [weak self] error in
      done.complete(())
      if error != nil { self?.end() }
    }
    return true
  }

  /// The task writes in the order it was handed the frames, so the last one's completion is all
  /// of them.
  func written() async {
    _ = try? await state.withLock({ $0.lastSend })?.value()
  }

  func close() {
    task.cancel(with: .normalClosure, reason: nil)
    end()
  }

  func cancel() {
    task.cancel()
    end()
  }

  private func readLoop() async {
    while !Task.isCancelled {
      do {
        switch try await task.receive() {
        case .string(let text): continuation.yield(.text(text))
        case .data(let data): continuation.yield(.text(String(decoding: data, as: UTF8.self)))
        @unknown default: continue
        }
      } catch {
        end()
        return
      }
    }
  }

  private func pingLoop() async {
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: pingInterval)
      } catch {
        return
      }
      task.sendPing { [weak self] error in
        if error != nil { self?.end() }
      }
    }
  }

  private static func httpDate(_ text: String) -> Date? {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "GMT")
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return format.date(from: text)
  }

  public var closeCode: Int? {
    task.closeCode == .invalid ? nil : task.closeCode.rawValue
  }

  /// Reports the end once, stops the loops and drops the task.
  private func end() {
    let loops: [Task<Void, Never>]? = state.withLock { state in
      if state.ended { return nil }
      state.ended = true
      return state.loops
    }
    guard let loops else { return }
    for loop in loops { loop.cancel() }
    task.cancel()
    continuation.yield(.closed)
    continuation.finish()
  }
}
