import Foundation

extension DatabaseObjectReference where Object: DatabaseEntity & IdentifiableDatabaseObject {

    /// The object in a context, `nil` when there is none with the identifier.
    public func resolve(in context: DatabaseContext<Object.Schema>) throws -> Object? {
        try Object.fetchFirst(id: id, in: context)
    }
}

extension Sequence {

    /// The objects in a context, in the order of the references, those that no longer exist left
    /// out. One fetch.
    public func resolve<Object: DatabaseEntity & IdentifiableDatabaseObject>(in context: DatabaseContext<Object.Schema>) throws -> [Object] where Element == DatabaseObjectReference<Object> {
        let ids = map(\.id)
        let objects = try Object.fetch(ids: ids, in: context)
        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}


//-------------------
// MARK: Contexts
//-------------------

extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    /// The same object in another context, `nil` when it doesn't exist there — deleted, or not
    /// saved yet by its own context.
    public func `in`(_ context: DatabaseContext<Schema>) -> Self? {
        if graph === context.graph {
            return self
        }
        return try? Self.fetchFirst(id: id, in: context)
    }

    /// The context of the object, `nil` once its work returned. Its `database` is the one whose
    /// work loaded the object, `nil` for a bare connection.
    public var databaseContext: DatabaseContext<Schema>? {
        graph.isInvalidated ? nil : DatabaseContext(graph: graph, database: graph.database as? Database<Schema>)
    }
}

extension Sequence where Element: DatabaseEntity & IdentifiableDatabaseObject {

    /// The same objects in another context, in order, those that don't exist there left out.
    public func `in`(_ context: DatabaseContext<Element.Schema>) -> [Element] {
        compactMap { $0.in(context) }
    }
}
