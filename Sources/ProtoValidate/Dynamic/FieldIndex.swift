internal import ProtoWire

/// A message's fields as they are on the wire, read in one pass and ordered by field number, each
/// number's occurrences in wire order, so that a field's occurrences are found by binary search.
struct FieldIndex: Sendable {
  let entries: [RawField]

  static let empty = FieldIndex(entries: [])

  init(entries: [RawField]) {
    self.entries = entries
  }

  /// The index of an encoded message.
  init(_ bytes: ArraySlice<UInt8>) throws(WireError) {
    var entries: [RawField] = []
    // A field takes at least two bytes; most messages have few, which this holds without growing.
    entries.reserveCapacity(min(bytes.count / 2, 16))
    var sorted = true
    var last: Int32 = 0
    var reader = WireReader(bytes)
    while let field = try reader.readField() {
      if field.number < last {
        sorted = false
      }
      last = field.number
      entries.append(field)
    }
    if !sorted {
      // Serializers write fields in number order, so this is rare; the sort keeps each number's
      // occurrences in wire order.
      entries = entries.enumerated()
        .sorted { ($0.element.number, $0.offset) < ($1.element.number, $1.offset) }
        .map(\.element)
    }
    self.entries = entries
  }

  /// The occurrences of the field `number`, in wire order.
  func occurrences(of number: Int32) -> ArraySlice<RawField> {
    var low = 0
    var high = entries.count
    while low < high {
      let mid = (low + high) / 2
      if entries[mid].number < number {
        low = mid + 1
      } else {
        high = mid
      }
    }
    var end = low
    while end < entries.count, entries[end].number == number {
      end += 1
    }
    return entries[low..<end]
  }

  /// Whether the field `number` appears.
  func contains(_ number: Int32) -> Bool {
    !occurrences(of: number).isEmpty
  }
}
