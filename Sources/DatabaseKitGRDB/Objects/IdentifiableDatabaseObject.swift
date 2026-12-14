import Foundation

/// A `DatabaseObject` carrying a business identifier, stored under `idKey`.
///
/// Every DatabaseKitGRDB entity has one — a row is addressed by its primary key — so the protocol adds
/// nothing to `DatabaseObject`: it is kept for the code written against AmphoraKit, where it
/// separates the entities with an identifier from the others. Everything that assumes an
/// identifier lives in its extensions: `fetch(id:)`, `fetchOrCreate(id:)`, `delete(ids:)`, and the
/// shared query members `.id(_:)` and `.ids(_:)`.
///
/// In a hierarchy, the identifier belongs to the root entity: its queries (`.id(_:)`) are the
/// root's, shared by every sub-entity.
///
public protocol IdentifiableDatabaseObject: DatabaseObject where RootEntity: IdentifiableDatabaseObject {
}
