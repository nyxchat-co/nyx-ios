import GRDB

/// A list parameter of a Room query, `IN (:name)`, which Room expands to one placeholder per value
/// when it runs the query: here the named placeholders `:name0, :name1, …` and their values, to
/// join to the query's other named arguments with `&+`.
///
/// An empty list gives `IN ()`, which SQLite reads as an empty set, as Room's expansion of an
/// empty list does.
struct SQLListParameter {
  /// The placeholders, separated by `, `, for the parentheses of `IN (…)`.
  let placeholders: String

  /// The values under their placeholders' names.
  let arguments: StatementArguments

  /// The parameter `name` holding `values`, in order.
  init(_ name: String, _ values: [String]) {
    var placeholders: [String] = []
    var arguments: [String: (any DatabaseValueConvertible)?] = [:]
    for (index, value) in values.enumerated() {
      placeholders.append(":\(name)\(index)")
      arguments["\(name)\(index)"] = value
    }
    self.placeholders = placeholders.joined(separator: ", ")
    self.arguments = StatementArguments(arguments)
  }
}
