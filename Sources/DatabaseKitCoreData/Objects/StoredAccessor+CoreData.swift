#if canImport(CoreData)
import CoreData

extension StoredAccessor {

    // The reads of a to-many declared `orderedBy:` over the set Core Data keeps: the engine has
    // no order to give, the sort descriptors sort the filtered objects in memory.

    /// A to-many relationship declared `orderedBy:`, zombies removed, sorted.
    public static func readOrdered<T: DatabaseObject & NSManagedObject>(_ objects: Set<T>, by sorts: [T.Sort]) -> [T] {
        sorted(read(objects), by: sorts)
    }

    /// A to-many relationship to a `SoftDeletable` declared `orderedBy:`, zombies and deleted
    /// objects removed, sorted.
    public static func readOrdered<T: SoftDeletable & NSManagedObject>(_ objects: Set<T>, by sorts: [T.Sort]) -> [T] {
        sorted(read(objects), by: sorts)
    }

    /// A to-many relationship to a `RelationshipFiltering` declared `orderedBy:`, zombies and
    /// filtered out objects removed, sorted.
    public static func readOrdered<T: RelationshipFiltering & NSManagedObject>(_ objects: Set<T>, by sorts: [T.Sort]) -> [T] {
        sorted(read(objects), by: sorts)
    }

    /// A to-many relationship to a `SoftDeletable` `RelationshipFiltering` declared `orderedBy:`,
    /// zombies, deleted and filtered out objects removed, sorted.
    public static func readOrdered<T: SoftDeletable & RelationshipFiltering & NSManagedObject>(_ objects: Set<T>, by sorts: [T.Sort]) -> [T] {
        sorted(read(objects), by: sorts)
    }

    /// A to-many relationship declared `orderedBy:` and `.unfiltered`, zombies removed only, sorted.
    public static func readOrderedUnfiltered<T: DatabaseObject & NSManagedObject>(_ objects: Set<T>, by sorts: [T.Sort]) -> [T] {
        sorted(objects.removingZombies(), by: sorts)
    }

    /// The objects sorted by the descriptors the sorts render to.
    private static func sorted<T: DatabaseObject & NSManagedObject>(_ objects: [T], by sorts: [T.Sort]) -> [T] {
        guard !sorts.isEmpty else { return objects }
        return (objects as NSArray).sortedArray(using: sorts.map(\.nsSortDescriptor)) as? [T] ?? objects
    }
}
#endif
