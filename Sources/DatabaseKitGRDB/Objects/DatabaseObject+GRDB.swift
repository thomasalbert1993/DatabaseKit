import Foundation
import GRDB

/// What a GRDB entity is: a `DatabaseEntity` subclass conforming to `IdentifiableDatabaseObject`
/// — a row is addressed by its primary key, so the context's graph is too. `@Entity` writes the
/// storage and overrides the class members of `DatabaseEntity` the graph and the schema read
/// (`tableName`, `typeColumn`, the column definitions, the initializers).
extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    /// Whether the entity is abstract in the context's schema: only its sub-entities have objects.
    public static func isAbstract(in context: DatabaseContext<Schema>) -> Bool {
        isAbstract
    }

    /// The object's identifier as a database value.
    var databaseIdentity: DatabaseValue {
        DatabaseValue.storage(id)
    }
}
