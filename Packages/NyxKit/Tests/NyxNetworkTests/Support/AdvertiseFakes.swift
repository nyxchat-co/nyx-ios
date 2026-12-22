import Foundation
import NyxProtocol
import NyxTestSupport
import os

@testable import NyxNetwork

/// A `ReceiveDidAttributesReading` that records every read and answers as the test scripts it: by
/// default a chat DID that wakes for a message, as Android's tests stub the mocked reader.
final class FakeAttributesReader: ReceiveDidAttributesReading {
  struct Read: Sendable, Equatable {
    let did: String
    let request: AdvertiseRequest
  }

  typealias Answer = @Sendable (Read) async throws -> AdvertiseAttrs?

  private let state = OSAllocatedUnfairLock(
    initialState: (reads: [Read](), answer: Answer?.none))

  /// The reads so far, oldest first.
  var reads: [Read] { state.withLock { $0.reads } }

  /// What every read answers from now on; nil answers a chat DID that wakes for a message.
  func answer(_ answer: Answer?) {
    state.withLock { $0.answer = answer }
  }

  /// Answers `attributes` for every read from now on.
  func answer(with attributes: AdvertiseAttrs?) {
    answer { _ in attributes }
  }

  func attributesFor(_ did: String, request: AdvertiseRequest) async throws -> AdvertiseAttrs? {
    let read = Read(did: did, request: request)
    let answer = state.withLock { state in
      state.reads.append(read)
      return state.answer
    }
    guard let answer else { return AdvertiseAttrs.of(.chat) }
    return try await answer(read)
  }
}

/// The body of a control frame, member by member, `wake` as its list.
func body(of frame: JSONObject) -> [String: JSONValue] {
  guard let body = frame.optJSONObject("body") else { return [:] }
  var members: [String: JSONValue] = [:]
  for key in body.keys {
    members[key] = body.opt(key)
  }
  return members
}
