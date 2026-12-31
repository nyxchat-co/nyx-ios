import Foundation
import NyxProtocol

/// Cuts the link archive into the chunks of `snapshot` items (navia's `docs/protocol.md`, 7.7).
public enum SnapshotChunker {
  public static func split(id: String, archive: Data, chunkBytes: Int = LinkItems.chunkBytes)
    -> [SnapshotChunk]
  {
    let count = max(1, (archive.count + chunkBytes - 1) / chunkBytes)
    return (0..<count).map { seq in
      let from = archive.startIndex + seq * chunkBytes
      let to = min(archive.endIndex, from + chunkBytes)
      return SnapshotChunk(
        id: id, seq: seq, last: seq == count - 1, data: archive.subdata(in: from..<to))
    }
  }
}

/// What taking one chunk led to.
public enum SnapshotStep: Sendable, Equatable {
  /// The chunk was the next one; more are to come.
  case progress
  /// The last chunk arrived: the whole archive.
  case complete(Data)
  /// The chunk is not the next of the snapshot being received, or the snapshot grew past its
  /// bound: it is dropped.
  case ignored
}

/// Puts the chunks of one snapshot back together. A snapshot starts at `seq` 0 and goes on in
/// order: a chunk of another snapshot, a repeat or a gap is dropped, since the sender's items
/// arrive in order over the link pair. A new `seq` 0 begins again. Bounded by `maxBytes`, so a
/// peer cannot fill the memory.
public struct SnapshotAssembler: Sendable {
  /// The largest archive taken: contacts, groups and settings, never messages.
  public static let maxBytes = 64 * 1024 * 1024

  private var id: String?
  private var next = 0
  private var data = Data()
  private let limit: Int

  public init(maxBytes: Int = Self.maxBytes) {
    limit = maxBytes
  }

  public mutating func take(_ chunk: SnapshotChunk) -> SnapshotStep {
    // The first chunk of the same snapshot again is a repeat, and drops nothing
    if chunk.seq == 0 && chunk.id != id {
      reset()
      id = chunk.id
    } else if chunk.id != id || chunk.seq != next {
      return .ignored
    }
    if data.count + chunk.data.count > limit {
      reset()
      return .ignored
    }
    data.append(chunk.data)
    next = chunk.seq + 1
    if !chunk.last { return .progress }
    let archive = data
    reset()
    return .complete(archive)
  }

  /// Forgets the snapshot in progress.
  public mutating func reset() {
    id = nil
    next = 0
    data = Data()
  }
}
