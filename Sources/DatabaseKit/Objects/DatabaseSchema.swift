import Foundation

/// A marker type naming a schema: the entities of one store.
///
/// A schema ties together a `Database`, its contexts and its entities at the type level: a
/// `DatabaseContext<Schema>` can only be handed to entities whose `Schema` matches, so contexts of
/// two different stores can never be mixed by accident.
///
/// Each engine refines it with what it needs to open the store: `CoreDataSchema` names the
/// managed object model, `GRDBSchema` lists the entities its tables are derived from.
public protocol DatabaseSchema: Sendable {
}
