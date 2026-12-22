/// Epoch millis of a directory timestamp, or nil when `text` is not exactly `YYYY-MM-DDTHH:MM:SSZ`
/// and a real instant in UTC.
///
/// The signed bytes carry the spelling, so two spellings of one instant must not both pass: the
/// shape is checked on the bytes before any calendar sees the text, and the fields are checked
/// against the real calendar instead of rolled over (Feb 30, hour 24, second 60). `navia-server`'s
/// `parse_timestamp` applies the same rule; `DirectoryTimestampTests` holds the shared vectors.
func parseDirectoryTimestamp(_ text: String) -> Int64? {
  let bytes = Array(text.utf8)
  // Digit runs of YYYY, MM, DD, HH, MM, SS and the separator that follows each of them.
  let layout: [(length: Int, separator: UInt8)] = [
    (4, UInt8(ascii: "-")), (2, UInt8(ascii: "-")), (2, UInt8(ascii: "T")),
    (2, UInt8(ascii: ":")), (2, UInt8(ascii: ":")), (2, UInt8(ascii: "Z")),
  ]
  guard bytes.count == 20 else { return nil }

  var fields: [Int64] = []
  var index = 0
  for (length, separator) in layout {
    var value: Int64 = 0
    for byte in bytes[index..<index + length] {
      guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
      value = value * 10 + Int64(byte - UInt8(ascii: "0"))
    }
    guard bytes[index + length] == separator else { return nil }
    fields.append(value)
    index += length + 1
  }
  let (year, month, day, hour, minute, second) =
    (fields[0], fields[1], fields[2], fields[3], fields[4], fields[5])

  let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
  let monthLengths: [Int64] = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  guard (1...12).contains(month), (1...monthLengths[Int(month) - 1]).contains(day),
    hour < 24, minute < 60, second < 60
  else { return nil }

  // Days since 1970-01-01 of the proleptic Gregorian date, counted from a March-based year.
  let shiftedYear = month <= 2 ? year - 1 : year
  let era = shiftedYear >= 0 ? shiftedYear / 400 : (shiftedYear - 399) / 400
  let yearOfEra = shiftedYear - era * 400
  let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
  let days = era * 146_097 + dayOfEra - 719_468
  return ((days * 24 + hour) * 60 + minute) * 60_000 + second * 1_000
}
