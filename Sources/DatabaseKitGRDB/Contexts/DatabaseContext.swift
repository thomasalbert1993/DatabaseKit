import Foundation
import GRDB

/// A context bound to a schema: the connection of one work and the graph of the entities it
/// loaded, given to the tasks of a `Database`.
///
/// Every `Database` API hands out and takes `DatabaseContext<Schema>`, so a context of one store
/// can never be given to the entities of another: the mix is a compile error. The entities read
/// and written through a context live as long as its work; once the work returned they are
/// zombies, and `save()` has written their changes in the work's transaction.
///
public struct DatabaseContext<Schema: DatabaseSchema> {

    /// The graph of the entities loaded in the context. The generated code reads it; the rest
    /// goes through the entities' APIs.
    public let graph: EntityGraph

    /// The database that created the context, `nil` for a context created on a bare connection.
    public let database: Database<Schema>?

    init(graph: EntityGraph, database: Database<Schema>?) {
        self.graph = graph
        self.database = database
    }

    /// Wraps a connection opened outside of a `Database`: for the tests and the migrations.
    ///
    /// - Parameter db: The connection, valid for the caller's work only.
    /// - Parameter readOnly: Whether the work is a read: a change then traps.
    public init(unsafe db: GRDB.Database, readOnly: Bool = false) where Schema: GRDBSchema {
        self.init(graph: EntityGraph(db: db, registry: EntityRegistry.registry(for: Schema.self), readOnly: readOnly, logger: nil), database: nil)
    }

    /// The connection, the pending changes written to it first: the escape hatch for raw SQL.
    public var db: GRDB.Database {
        get throws {
            try graph.db
        }
    }

    /// Whether the context is a read: nothing is saved, a change traps.
    public var isReadOnly: Bool {
        graph.isReadOnly
    }

    /// Whether the context's work changed anything since its last save.
    public var hasChanges: Bool {
        graph.hasChanges
    }

    /// Writes the pending changes on the connection. The work's transaction commits them when it
    /// returns. The context then has no changes, as a saved Core Data context.
    public func save() throws {
        try graph.saveChanges()
        graph.didSave()
    }

    /// Writes the pending changes when there are any.
    public func saveIfNeeded() throws {
        if graph.hasChanges {
            try save()
        }
    }

    /// Marks an object of the schema for deletion.
    public func delete<T: DatabaseEntity & IdentifiableDatabaseObject>(_ object: T) where T.Schema == Schema {
        graph.delete(object)
    }

    /// The failures the getters couldn't throw are logged here.
    var logger: (any DatabaseLogging)? {
        database?.configuration.logger
    }
}
