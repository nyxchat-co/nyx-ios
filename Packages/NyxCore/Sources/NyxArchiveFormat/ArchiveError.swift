/// Why archive bytes cannot be read: the port of nyx-android's `ArchiveCorruptException` and
/// `ArchiveTooNewException`, with the failures of the cipher.
///
/// What the source of the bytes throws is never one of these: it reaches the caller as it is, so
/// the caller knows whether the source or the archive failed.
public enum ArchiveError: Error, Equatable, Sendable {
  /// The bytes are damaged, cut short, or not an archive of ours.
  case corrupt

  /// The archive was written by a newer Nyx than this reader.
  case tooNew

  /// The cipher refused the stream: its head is damaged or a segment does not authenticate. Where
  /// nyx-android's Tink stream throws an `IOException` for the same.
  case cipher
}

/// Why a write to an archive is refused before any byte of the record is written.
public enum ArchiveWriteError: Error, Equatable, Sendable {
  /// A record type outside 0...255 or the END type, a record above the cap, a media name that is
  /// empty or longer than 65535 bytes, or a media file that does not fit one record: Kotlin's
  /// `IllegalArgumentException` of `require`.
  case invalidArgument

  /// A media file ended before its declared size: Kotlin's `IOException`, so a file that shrank
  /// under the export fails the archive instead of writing a record whose length lies.
  case mediaShorterThanItsSize
}
