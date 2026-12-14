import Foundation

/// The errors a `Database` reports on its own.
public enum DatabaseError: Error, Equatable, Sendable {

    /// `setup()` hasn't run, or failed.
    case notSetUp

    /// The store was destroyed and recreated (`clear()`) after the task was queued: the task
    /// is stale and its work no longer applies.
    case storeCleared

    /// No store is loaded: it failed to open or to be recreated.
    case storeUnavailable

    /// `fetch(id:)` found no object with the identifier.
    case notFound(entity: String, id: String)

    /// `create(id:in:)` found an object with the identifier already.
    case alreadyExists(entity: String, id: String)

    /// The entity is abstract: only its sub-entities have objects.
    case abstractEntity(String)

    /// A row's type value names no entity of the schema.
    case unknownEntityType(table: String, typeValue: String)

    /// A relationship read through a key path or a join needs a definition the entity lacks.
    case undefinedRelationship(entity: String, name: String)
}
