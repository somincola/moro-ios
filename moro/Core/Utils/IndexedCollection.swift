//
//  IndexedCollection.swift
//  moro
//
//  A zero-copy `(offset, element)` view of an array, for ForEach rows that need their index.
//

import Foundation

/// `ForEach(Array(items.enumerated()), …)` copies every element into a new array of tuples
/// on each body pass; for a timeline of hundreds of posts that is a full copy every time the
/// view model publishes. This wraps the same array (copy-on-write, no copy) and builds each
/// pair only when SwiftUI asks for it. Elements match `enumerated()`: `(offset:, element:)`.
public struct IndexedCollection<Base: RandomAccessCollection>: RandomAccessCollection
where Base.Index == Int {
    public let base: Base

    public init(base: Base) {
        self.base = base
    }

    public var startIndex: Int { base.startIndex }
    public var endIndex: Int { base.endIndex }

    public subscript(position: Int) -> (offset: Int, element: Base.Element) {
        (position - base.startIndex, base[position])
    }
}

public extension RandomAccessCollection where Index == Int {
    /// Same pairs as `enumerated()`, as a random-access collection ForEach can use directly.
    func indexed() -> IndexedCollection<Self> {
        IndexedCollection(base: self)
    }
}
