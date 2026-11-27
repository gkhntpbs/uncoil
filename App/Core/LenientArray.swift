import Foundation

/// An array decoded one element at a time, keeping what it cannot read.
///
/// A persisted list is only as readable as its least readable element: one
/// record naming a provider this build does not know — written by a newer
/// build, or left behind by a downgrade — used to fail the whole decode, and
/// the store that owned the file then started empty and saved that over the
/// user's data. Here an element that does not decode is kept as raw JSON and
/// written back after the readable ones, so the siblings load and nothing is
/// lost on the next save.
struct LenientArray<Element: Codable>: Codable {
    var elements: [Element]
    /// Elements this build could not decode, exactly as they were.
    var preserved: [JSONValue]

    init(elements: [Element], preserved: [JSONValue] = []) {
        self.elements = elements
        self.preserved = preserved
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        var preserved: [JSONValue] = []
        while !container.isAtEnd {
            // A failed decode does not advance the container, so the same
            // element is then read again as plain JSON.
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                preserved.append(try container.decode(JSONValue.self))
            }
        }
        self.elements = elements
        self.preserved = preserved
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for element in elements { try container.encode(element) }
        for raw in preserved { try container.encode(raw) }
    }
}

extension LenientArray: Equatable where Element: Equatable {}
