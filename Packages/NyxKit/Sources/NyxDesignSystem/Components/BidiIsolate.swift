/// A name another person chose, set inside a sentence: nyx-android's
/// `BidiFormatter.getInstance().unicodeWrap(name)` of the modals that show one.
///
/// A name in a script that runs the other way would reorder the words around it and put its
/// punctuation on the wrong side. Between a first-strong isolate and its end, U+2068 and U+2069,
/// the name's own text decides its direction and nothing in it reaches outside. A name made for
/// display (`DisplayNameSanitizer`) holds neither character, so it cannot end the isolate early.
public enum BidiIsolate {
  /// `name` between U+2068 and U+2069.
  public static func wrap(_ name: String) -> String {
    "\u{2068}\(name)\u{2069}"
  }
}
