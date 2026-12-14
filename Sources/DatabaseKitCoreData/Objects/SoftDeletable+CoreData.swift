#if canImport(CoreData)
import CoreData

extension SoftDeletable where Self: NSManagedObject {

    /// Whether the object is marked deleted.
    public var isSoftDeleted: Bool {
        let value = self.value(forKey: Self.softDeletion.key)
        switch Self.softDeletion {
            case .flag:
                return (value as? Bool) ?? false
            case .date:
                return value is Date
        }
    }

    /// When the object was marked deleted: the deletion date of a `.date` entity, `nil` for a
    /// live object or a `.flag` entity, which doesn't record it.
    public var softDeletionDate: Date? {
        guard case .date(let key) = Self.softDeletion else { return nil }
        return value(forKey: key) as? Date
    }
}

extension DatabaseObject where Self: NSManagedObject {

    /// The predicate a typed query fetches with: the query's, and — for a `SoftDeletable` entity,
    /// unless the query asks for them or names an identifier — the soft-deleted objects left out.
    static func filteredPredicate(_ query: Query?) -> NSPredicate? {
        guard let softDeletable = Self.self as? any SoftDeletable.Type else {
            return query?.nsPredicate
        }
        if let expression = query?.expression {
            let namesIdentifier = (Self.self as? any IdentifiableDatabaseObject.Type).map { expression.mentions(key: $0.idKey) } ?? false
            if expression.includesSoftDeleted || namesIdentifier {
                return expression.nsPredicate
            }
        }
        let softDeletion = softDeletable.softDeletion
        let live = softDeletion.liveFragment(forKey: softDeletion.key).nsPredicate
        guard let predicate = query?.nsPredicate else {
            return live
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, live])
    }
}
#endif
