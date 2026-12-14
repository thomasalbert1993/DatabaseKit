import Foundation

extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    /// Whether the object was deleted, or its context's work returned — the state an object kept
    /// past its work is in.
    public var isZombie: Bool {
        isDeleted || graph.isInvalidated
    }
}
