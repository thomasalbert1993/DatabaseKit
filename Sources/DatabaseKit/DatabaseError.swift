import Foundation

/// The errors a `Database` reports on its own.
public enum DatabaseError: Error, Equatable, Sendable {

    /// `setup()` hasn't run, or failed with `LoadFailurePolicy.propagate`.
    case notSetUp

    /// The store was destroyed and recreated (`clear()`) after the task was queued: the task
    /// is stale and its work no longer applies.
    case storeCleared

    /// No store is loaded: it failed to open or to be recreated.
    case storeUnavailable

    /// `clear()` waited for the running tasks longer than its timeout (Core Data). The store is
    /// intact; the tasks queued before the call stay cancelled.
    case clearTimedOut

    /// `fetch(id:)` found no object with the identifier.
    case notFound(entity: String, id: String)

    /// `create(id:in:)` found an object with the identifier already.
    case alreadyExists(entity: String, id: String)

    /// The entity is abstract: only its sub-entities have objects.
    case abstractEntity(String)

    /// A row's type value names no entity of the schema (GRDB).
    case unknownEntityType(table: String, typeValue: String)

    /// A relationship read through a key path or a join needs a definition the entity lacks (GRDB).
    case undefinedRelationship(entity: String, name: String)

    /// The `inverseKey:` of a relationship names neither a column nor a many-to-many relationship
    /// of the targets (GRDB): a typo, checked when the database is set up.
    case unknownInverseKey(entity: String, relationship: String, key: String)

    /// The context holds no connection to hand out (GRDB's view context): its `db` can't be read,
    /// `withConnection(_:)` runs a body on one.
    case connectionUnavailable
}
