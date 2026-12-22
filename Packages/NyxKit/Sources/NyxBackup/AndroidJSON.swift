import NyxArchiveFormat
import NyxProtocol

/// The typed getters of Android's `org.json.JSONObject` that the archive's manifest and settings
/// records are read with, over the port of the object. A member that is missing or cannot be
/// coerced throws `ArchiveError.corrupt`, where Android throws a `JSONException` that the
/// importer turns into `ArchiveCorruptException`.
extension JSONObject {
  /// `getInt(name)`: an integer cut to 32 bits as `Number.intValue()` cuts it, a double cut
  /// toward zero within the `Int` range (`(int) value`), a string that `Double.parseDouble` reads
  /// cut the same way.
  func androidInt(_ name: String) throws -> Int32 {
    switch opt(name) {
    case .integer(let value)?:
      return Int32(truncatingIfNeeded: value)
    case .double(let value)?:
      if value.isNaN { return 0 }
      if value >= Double(Int32.max) { return Int32.max }
      if value <= Double(Int32.min) { return Int32.min }
      return Int32(value)
    case .string?:
      return Int32(clamping: try androidLong(name))
    default:
      throw ArchiveError.corrupt
    }
  }

  /// `getLong(name)`: as `optLong(_:fallback:)` reads a member, but a member that cannot be read
  /// throws.
  func androidLong(_ name: String) throws -> Int64 {
    switch opt(name) {
    case .integer?, .double?, .string?: break
    default: throw ArchiveError.corrupt
    }
    // A value that reads gives the same number whatever the fallback; one that does not gives it
    let first = optLong(name, fallback: 0)
    guard first == optLong(name, fallback: 1) else { throw ArchiveError.corrupt }
    return first
  }

  /// `getBoolean(name)`: a boolean, or a string that spells `true` or `false` in any case.
  func androidBoolean(_ name: String) throws -> Bool {
    switch opt(name) {
    case .bool?, .string?: break
    default: throw ArchiveError.corrupt
    }
    let first = optBoolean(name, fallback: false)
    guard first == optBoolean(name, fallback: true) else { throw ArchiveError.corrupt }
    return first
  }

  /// `getString(name)`: any member that is there, as text; a missing member throws.
  func androidString(_ name: String) throws -> String {
    do {
      return try getString(name)
    } catch {
      throw ArchiveError.corrupt
    }
  }
}
