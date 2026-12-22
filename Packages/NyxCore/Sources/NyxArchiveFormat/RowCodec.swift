import NyxProtocol

/// A value of a SQLite column: what Android's `Cursor` reads by `getType`.
public enum RowValue: Sendable, Equatable {
  case null
  case integer(Int64)
  case real(Double)
  case text(String)
  case blob([UInt8])
}

// A row reads as its literals where the rows of a table are written out by hand.
extension RowValue: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) { self = .text(value) }
}

extension RowValue: ExpressibleByIntegerLiteral {
  public init(integerLiteral value: Int64) { self = .integer(value) }
}

extension RowValue: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: Bool) { self = .integer(value ? 1 : 0) }
}

extension RowValue: ExpressibleByNilLiteral {
  public init(nilLiteral: ()) { self = .null }
}

/// One row of a table: the columns in the order the table has them. A name is the same as another
/// only when its code units are, as the `String` keys of Android's `LinkedHashMap` are.
public struct ArchiveRow: Sendable, Equatable {
  public struct Column: Sendable, Equatable {
    public var name: String
    public var value: RowValue

    public init(_ name: String, _ value: RowValue) {
      self.name = name
      self.value = value
    }

    public static func == (lhs: Column, rhs: Column) -> Bool {
      lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.value == rhs.value
    }
  }

  public var columns: [Column]

  public init(_ columns: [Column]) {
    self.columns = columns
  }

  /// The value of the column `name`, compared by code units.
  public subscript(name: String) -> RowValue? {
    columns.first { $0.name.utf8.elementsEqual(name.utf8) }?.value
  }
}

/// The JSON of a `0x02` rows record, `{"t": table, "rows": [{column: value}]}`: the port of
/// nyx-android's `RowCodec`. A value is `null`, an integer, a real, a string, or `{"b": base64}`
/// for a BLOB. Columns are named, so a reader skips the ones it does not know and fills the ones it
/// lacks from the column defaults.
public enum RowCodec {
  /// The JSON object of one row.
  ///
  /// - Throws: `JSONError` for a real that is a NaN or an infinity, which org.json cannot write.
  public static func encodeRow(_ row: ArchiveRow) throws(JSONError) -> JSONObject {
    var json = JSONObject()
    for column in row.columns {
      switch column.value {
      case .null: try json.put(column.name, .null)
      case .blob(let bytes):
        json.put(column.name, JSONObject(["b": .string(AndroidBase64.encode(bytes))]))
      case .integer(let number): json.put(column.name, number)
      case .real(let number): try json.put(column.name, .double(number))
      case .text(let text): json.put(column.name, text)
      }
    }
    return json
  }

  /// The payload of a rows record: `rows` are the objects `encodeRow(_:)` gave.
  public static func encodeRecord(table: String, rows: [JSONObject]) -> [UInt8] {
    var array = JSONArray()
    for row in rows { array.put(.object(row)) }
    var json = JSONObject()
    json.put("t", table)
    json.put("rows", array)
    // A row holds no NaN or infinity, which `encodeRow(_:)` refuses, so the text is always there
    return Array((json.serialized() ?? "").utf8)
  }

  public struct Decoded: Sendable, Equatable {
    public var table: String
    public var rows: [ArchiveRow]

    public init(table: String, rows: [ArchiveRow]) {
      self.table = table
      self.rows = rows
    }
  }

  /// The table and rows of a rows record.
  ///
  /// - Throws: `ArchiveError.corrupt` when the payload is not a rows record, or a value is of a
  ///   kind a row never holds, or a BLOB is not base64.
  public static func decodeRecord(_ payload: [UInt8]) throws(ArchiveError) -> Decoded {
    let json: JSONObject
    let table: String
    do {
      json = try JSONObject(parsing: String(decoding: payload, as: UTF8.self))
      table = try json.getString("t")
    } catch {
      throw ArchiveError.corrupt
    }
    guard let array = json.optJSONArray("rows") else { throw ArchiveError.corrupt }
    var rows: [ArchiveRow] = []
    rows.reserveCapacity(array.count)
    for index in 0..<array.count {
      guard let object = array.optJSONObject(index) else { throw ArchiveError.corrupt }
      var columns: [ArchiveRow.Column] = []
      columns.reserveCapacity(object.count)
      for (name, value) in object.entries {
        columns.append(ArchiveRow.Column(name, try decodeValue(value)))
      }
      rows.append(ArchiveRow(columns))
    }
    return Decoded(table: table, rows: rows)
  }

  private static func decodeValue(_ value: JSONValue) throws(ArchiveError) -> RowValue {
    switch value {
    case .null: return .null
    case .object(let object):
      guard let text = try? object.getString("b"), let bytes = AndroidBase64.decode(text) else {
        throw ArchiveError.corrupt
      }
      return .blob(bytes)
    case .integer(let number): return .integer(number)
    case .double(let number): return .real(number)
    case .string(let text): return .text(text)
    case .bool, .array: throw ArchiveError.corrupt
    }
  }
}
