import Foundation

extension DatabaseObject {

    /// Whether the object was deleted, or its context's work returned — the state an object kept
    /// past its work is in.
    public var isZombie: Bool {
        isDeleted || graph.isInvalidated
    }

    /// The object, or `nil` when it is a zombie.
    public var nilIfZombie: Self? {
        isZombie ? nil : self
    }
}

extension Array where Element: DatabaseObject {
    /// The objects that are not zombies.
    public func removingZombies() -> [Element] {
        filter { !$0.isZombie }
    }
}

extension Set where Element: DatabaseObject {
    /// The objects that are not zombies.
    public func removingZombies() -> [Element] {
        filter { !$0.isZombie }
    }
}
