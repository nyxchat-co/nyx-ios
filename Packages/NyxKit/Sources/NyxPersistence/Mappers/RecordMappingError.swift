/// Why a mapper refused a record or its input: what nyx-android's mappers throw.
public enum RecordMappingError: Error, Equatable, Sendable, CustomStringConvertible {
  /// A text column held a name its Kotlin enum has no constant for, which Android's `valueOf`
  /// refuses with an `IllegalArgumentException`. Names the column, never the value.
  case unknownEnumName(column: String)

  /// `ContactMapper.toEntities(_:dids:)` got more contacts than DIDs or fewer: Kotlin's `require`
  /// failure, with its message.
  case contactsAndDidsDiffer

  public var description: String {
    switch self {
    case .unknownEnumName(let column): "No enum constant for the column \(column)"
    case .contactsAndDidsDiffer: "Contacts and DIDs lists must have the same size"
    }
  }
}

/// Kotlin's lookup of an enum constant by name: `valueOf(name)` and
/// `entries.firstOrNull { it.name == name }`.
enum KotlinEnumName {
  /// The case of `E` whose raw value, the Kotlin name, is `name` code unit for code unit, as Java's
  /// `String.equals` compares, where Swift's `==` takes canonically equivalent text (the Kelvin
  /// sign for a `K`) for the same; nil when there is none.
  static func value<E: RawRepresentable & CaseIterable>(_ name: String, of type: E.Type = E.self)
    -> E? where E.RawValue == String
  {
    E.allCases.first { $0.rawValue.utf8.elementsEqual(name.utf8) }
  }

  /// `valueOf(name)`: the case of `E` named `name`.
  ///
  /// - Throws: `RecordMappingError.unknownEnumName(column:)`, naming `column`, when `E` has none.
  static func valueOf<E: RawRepresentable & CaseIterable>(_ name: String, column: String)
    throws(RecordMappingError) -> E where E.RawValue == String
  {
    guard let value = value(name, of: E.self) else {
      throw .unknownEnumName(column: column)
    }
    return value
  }
}
