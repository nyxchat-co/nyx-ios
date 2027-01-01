import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// `CodeRelay` over `RootRequests`: a linked device hands the one-time word code a person typed to
/// the main device, which runs its own take-code use case and answers (navia's
/// `docs/protocol.md`, 7.7, `ask` with `take-code`).
public struct MainDeviceCodeRelay: CodeRelay {
  private let requests: any MainDeviceAsking
  private let directory: DeviceDirectory
  private let clock: any NyxClock

  public init(
    requests: any MainDeviceAsking, directory: DeviceDirectory,
    clock: any NyxClock = SystemClock()
  ) {
    self.requests = requests
    self.directory = directory
    self.clock = clock
  }

  public func isLinked() async -> Bool {
    (try? await directory.isMain()) == false
  }

  public func take(words: String) async -> CodeRelayAnswer {
    answer(
      await requests.ask(
        Ask.takeCode, args: JSONObject(["code": .string(words)]), timeout: RootRequests.timeout))
  }

  public func showCode() async -> CodeRelayShown {
    let reply = await requests.ask(
      Ask.showCode, args: JSONObject(), timeout: RootRequests.timeout)
    if case .done(let result) = reply, let code = result.optNonEmptyString("code") {
      return .code(code)
    }
    return answer(reply) == .mainOnly ? .mainOnly : .failed
  }

  /// The QR text goes as the `code` of a `take-code`: the main device tells a word code from an
  /// invite by its shape.
  public func scan(text: String) async -> CodeRelayAnswer {
    await take(words: text)
  }

  public func createGroup(name: String) async -> CodeRelayAnswer {
    answer(
      await requests.askOnce(
        Ask.createGroup, args: JSONObject(["name": .string(name)]), timeout: RootRequests.timeout))
  }

  public func acceptGroup(_ invite: IncomingGroupInvite) async -> CodeRelayAnswer {
    // Our row of the invite means nothing to the main device, whose own is another: `group` and
    // `inviter` name it. `group_id` still carries the row, as 1.0 sends it
    let args = JSONObject([
      "group_id": .string(invite.id), "group": .string(invite.groupId),
      "inviter": .string(invite.inviterGroupDid),
    ])
    return answer(
      await requests.ask(Ask.acceptGroup, args: args, timeout: RootRequests.timeout))
  }

  public func inviteToGroup(id: String, pairwiseDid: String) async -> CodeRelayAnswer {
    let args = JSONObject([
      "group_id": .string(id), "members": .array(JSONArray([.string(pairwiseDid)])),
      "at": .integer(clock.currentTimeMillis),
    ])
    return answer(
      await requests.ask(Ask.inviteGroup, args: args, timeout: RootRequests.timeout))
  }

  private func answer(_ reply: RootRequests.Reply) -> CodeRelayAnswer {
    switch reply {
    case .done: .taken
    case .timedOut, .noMainDevice: .mainAway
    case .failed(RootRequests.errorInvalid): .invalid
    case .failed(RootRequests.errorKnown): .known
    case .failed(RootRequests.errorUnsupported): .outdated
    case .failed(RootRequests.errorMainOnly): .mainOnly
    case .failed(RootRequests.errorStale), .lapsed: .clocksDiffer
    case .failed: .refused
    }
  }
}
