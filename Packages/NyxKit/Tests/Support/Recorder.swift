/// What a test's closures record on the main actor, in order: the callbacks a screen is given.
@MainActor
public final class Recorder<Value> {
  public private(set) var values: [Value] = []

  public init() {}

  public func append(_ value: Value) {
    values.append(value)
  }
}
