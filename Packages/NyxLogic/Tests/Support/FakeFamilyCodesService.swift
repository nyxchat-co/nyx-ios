import NyxDomain
import os

/// A `FamilyCodesService` that answers from what a test sets, and records what was asked.
public final class FakeFamilyCodesService: FamilyCodesService {
  public struct State: Sendable {
    public var codes: [String]
    public var knowsAll = true
    public var result: SlotsResult?
    public var calls: [String] = []
  }

  private let box: OSAllocatedUnfairLock<State>

  public init(codes: [String] = []) {
    box = OSAllocatedUnfairLock(initialState: State(codes: codes))
  }

  public func update(_ change: @Sendable (inout State) -> Void) { box.withLock { change(&$0) } }
  public var calls: [String] { box.withLock { $0.calls } }

  public func list() async -> [String] { box.withLock { $0.codes } }

  public func knowsAll() async -> Bool { box.withLock { $0.knowsAll } }

  public func add(confirmed: Bool) async -> SlotsResult {
    box.withLock {
      $0.calls.append(confirmed ? "add:confirmed" : "add")
      return $0.result ?? .done($0.codes + ["new"])
    }
  }

  public func remove(_ code: String) async -> SlotsResult {
    box.withLock {
      $0.calls.append("remove:\(code)")
      return $0.result ?? .done($0.codes.filter { $0 != code })
    }
  }

  public func reset() async -> SlotsResult {
    box.withLock {
      $0.calls.append("reset")
      return $0.result ?? .done([])
    }
  }
}
