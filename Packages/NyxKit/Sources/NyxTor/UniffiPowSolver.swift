import Foundation
@preconcurrency import NaviaTor
import NyxOnion

/// `PowSolver` over navia-tor's `powSolve`: the search runs on the library's own threads. A
/// cancelled caller cancels the native search through its `PowCancel` token, which stops within one
/// block of hashes.
public struct UniffiPowSolver: PowSolver {
  public init() {}

  public func solve(nonce: Data, did: String, bits: Int) async throws -> UInt64 {
    guard let bits = UInt32(exactly: bits) else {
      throw TorEngineError(code: "invalid_pow_argument")
    }
    let cancel = PowCancel()
    do {
      return try await withTaskCancellationHandler {
        try await powSolve(nonce: nonce, did: did, bits: bits, cancel: cancel)
      } onCancel: {
        cancel.cancel()
      }
    } catch let error as TorError {
      throw TorEngineError(code: UniffiTorEngine.code(of: error))
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw TorEngineError(code: UniffiTorEngine.codeInternal)
    }
  }
}
