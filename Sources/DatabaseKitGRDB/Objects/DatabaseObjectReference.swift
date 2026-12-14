import Foundation

/// A `Sendable` handle on an object, by identifier: what crosses tasks and actors, resolved again
/// in the context that needs the object.
///
/// ```swift
/// let reference = note.reference                       // in the note's context
/// try await database.enqueueBackgroundTaskAndSave { context in
///     guard let note = try reference.resolve(in: context) else { return }
///     …
/// }
/// ```
///
/// Typed by the entity it was taken from: a sub-entity's reference resolves to the sub-entity.
public struct DatabaseObjectReference<Object: DatabaseObject>: Sendable, Hashable, Identifiable {

    /// The identifier of the object.
    public let id: Object.ID

    /// A reference to the object with the identifier.
    public init(id: Object.ID) {
        self.id = id
    }

    /// A reference to the object.
    public init(_ object: Object) {
        self.id = object.id
    }

    /// The object in a context, `nil` when there is none with the identifier.
    public func resolve(in context: DatabaseContext<Object.Schema>) throws -> Object? {
        try Object.fetchFirst(id: id, in: context)
    }
}

extension DatabaseObject {
    /// A `Sendable` reference to the object.
    public var reference: DatabaseObjectReference<Self> {
        DatabaseObjectReference(self)
    }
}

extension Sequence {
    /// The objects in a context, in the order of the references, those that no longer exist left
    /// out. One fetch.
    public func resolve<Object>(in context: DatabaseContext<Object.Schema>) throws -> [Object] where Element == DatabaseObjectReference<Object> {
        let ids = map(\.id)
        let objects = try Object.fetch(ids: ids, in: context)
        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}

//-------------------
// MARK: Contexts
//-------------------

extension DatabaseObject {

    /// The same object in another context, `nil` when it doesn't exist there — deleted, or not
    /// saved yet by its own context.
    public func `in`(_ context: DatabaseContext<Schema>) -> Self? {
        if graph === context.graph {
            return self
        }
        return try? Self.fetchFirst(id: id, in: context)
    }

    /// The context of the object, `nil` once its work returned.
    public var databaseContext: DatabaseContext<Schema>? {
        graph.isInvalidated ? nil : DatabaseContext(graph: graph, database: nil)
    }
}

extension Sequence where Element: DatabaseObject {
    /// The same objects in another context, in order, those that don't exist there left out.
    public func `in`(_ context: DatabaseContext<Element.Schema>) -> [Element] {
        compactMap { $0.in(context) }
    }
}
