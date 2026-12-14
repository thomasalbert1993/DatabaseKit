import Foundation

/// A typed fetch: which objects (`query`), in what order (`sorts`), how many (`limit`), built from
/// an entity's generated `Query` and `Sort`. The engine runs it: `fetch(request:in:)`.
///
/// ```swift
/// extension Note {
///     static func request(projectId: String) -> Request<Note> {
///         Request(matching: .projectId(projectId), sortedBy: [.createdAt])
///     }
/// }
///
/// let notes = try Note.fetch(request: Note.request(projectId: id), in: context)
/// ```
///
/// A value: build variants with `sorted(by:)`, `limited(to:)` and `filtered(by:)`.
///
public struct Request<Root: DatabaseObject> {

    /// The condition the objects match, `nil` for all of them.
    public var query: Root.Query?

    /// The sort, first descriptor first.
    public var sorts: [Root.Sort]

    /// The maximum number of objects, `nil` for no limit.
    public var limit: Int?

    /// A request on the objects matching the query.
    public init(matching query: Root.Query? = nil, sortedBy sorts: [Root.Sort] = [], limit: Int? = nil) {
        self.query = query
        self.sorts = sorts
        self.limit = limit
    }

    /// A request on the objects matching every query.
    public init(matching queries: [Root.Query], sortedBy sorts: [Root.Sort] = [], limit: Int? = nil) {
        self.init(matching: Root.Query.all(of: queries), sortedBy: sorts, limit: limit)
    }

    /// The same request, sorted otherwise.
    public func sorted(by sorts: [Root.Sort]) -> Self {
        var copy = self
        copy.sorts = sorts
        return copy
    }

    /// The same request, limited.
    public func limited(to limit: Int?) -> Self {
        var copy = self
        copy.limit = limit
        return copy
    }

    /// The same request, narrowed by another condition.
    public func filtered(by query: Root.Query) -> Self {
        var copy = self
        copy.query = self.query.map { .init(.and($0.expression, query.expression)) } ?? query
        return copy
    }
}
