import Foundation

/// The storage engine an entity is declared for, the `store:` argument of `@Entity`.
///
/// The engines share the declarations (`@Entity`, `@Attribute`, `@Relationship`), the typed
/// queries and the conversions of this module; each adds its own `Database` and `DatabaseContext`:
/// `DatabaseKitCoreData` over Core Data, `DatabaseKitGRDB` over GRDB.
public enum EntityStore: Sendable, Hashable {
    /// Core Data: an `NSManagedObject` subclass over an `.xcdatamodeld`.
    case coreData
    /// GRDB: a `DatabaseEntity` subclass over SQLite tables derived from the entities.
    case grdb
    /// Both expansions, in `#if canImport(DatabaseKitCoreData)` blocks: the engine the file imports.
    case automatic
}
