/// Whether a secret code is set: nyx-android's `IsHiddenCodeSetUseCase`. Asked when a hide or a
/// hidden note to self is opened.
public struct IsHiddenCodeSetUseCase: NoParamsUseCase {
  private let hiddenCodes: any HiddenCodeRepository

  public init(hiddenCodes: any HiddenCodeRepository) {
    self.hiddenCodes = hiddenCodes
  }

  public func callAsFunction() async throws -> Bool {
    try await hiddenCodes.isSet()
  }
}

/// Whether a chat-list search query is the secret code, or the code typed into the sheet a hide or
/// a hidden note to self opens: nyx-android's `MatchHiddenCodeUseCase`. Called for every non-blank
/// query, whatever its shape, so a right code and a wrong one cost the same.
public struct MatchHiddenCodeUseCase: UseCase {
  private let hiddenCodes: any HiddenCodeRepository

  public init(hiddenCodes: any HiddenCodeRepository) {
    self.hiddenCodes = hiddenCodes
  }

  public func callAsFunction(_ candidate: String) async -> Bool {
    await hiddenCodes.matches(candidate)
  }
}

/// Sets the secret code, replacing the one before, and hides the conversations in `hide` with it in
/// one transaction: nyx-android's `SetHiddenCodeUseCase`. The caller asks the PIN first: the PIN is
/// the authority to set or replace the code.
public struct SetHiddenCodeUseCase: Sendable {
  /// The code and the conversations the first hide covers, as one value for the view models, which
  /// take the use case as `any UseCase`.
  public struct Params: Sendable, Hashable, CustomStringConvertible {
    public var code: String
    public var hide: [String]

    public init(code: String, hide: [String] = []) {
      self.code = code
      self.hide = hide
    }

    /// Neither the code nor the ids.
    public var description: String { "SetHiddenCodeUseCase.Params(hide: \(hide.count))" }
  }

  private let hiddenCodes: any HiddenCodeRepository

  public init(hiddenCodes: any HiddenCodeRepository) {
    self.hiddenCodes = hiddenCodes
  }

  /// - Throws: `HiddenCodeError.invalidCode` when `code` is not a valid secret code.
  public func callAsFunction(_ code: String, hide: [String] = []) async throws {
    try await hiddenCodes.setCode(code, hide: hide)
  }
}

/// Removes the secret code and unhides every hidden conversation. The caller asks the PIN first.
public struct RemoveHiddenCodeUseCase: NoParamsUseCase {
  private let hiddenCodes: any HiddenCodeRepository

  public init(hiddenCodes: any HiddenCodeRepository) {
    self.hiddenCodes = hiddenCodes
  }

  public func callAsFunction() async throws {
    try await hiddenCodes.removeCode()
  }
}

extension SetHiddenCodeUseCase: UseCase {
  public func callAsFunction(_ params: Params) async throws {
    try await callAsFunction(params.code, hide: params.hide)
  }
}
