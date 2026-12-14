import Foundation
import GRDB

extension SoftDeletable where Self: DatabaseEntity {

    /// Whether the object is marked deleted.
    public var isSoftDeleted: Bool {
        let value = storageValue(forKey: Self.softDeletion.key)
        switch Self.softDeletion {
            case .flag:
                if let flag = value as? Bool { return flag }
                if let number = value as? Int { return number != 0 }
                return false
            case .date:
                return value is Date
        }
    }

    /// When the object was marked deleted: the deletion date of a `.date` entity, `nil` for a
    /// live object or a `.flag` entity, which doesn't record it.
    public var softDeletionDate: Date? {
        guard case .date(let key) = Self.softDeletion else { return nil }
        return storageValue(forKey: key) as? Date
    }
}

extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    /// The condition a typed query fetches with, on the table an alias names: the query's, and —
    /// for a `SoftDeletable` entity, unless the query asks for them or names an identifier — the
    /// soft-deleted objects left out.
    static func filteredFragment(_ query: Query?, alias: String, registry: EntityRegistry) -> SQLFragment? {
        let rendered = query.map { $0.expression.fragment(entity: Self.self, alias: alias, registry: registry) }
        guard let softDeletable = Self.self as? any SoftDeletable.Type else {
            return rendered
        }
        if let expression = query?.expression {
            if expression.includesSoftDeleted || expression.mentions(key: idKey) {
                return rendered
            }
        }
        let softDeletion = softDeletable.softDeletion
        let live = softDeletion.liveFragment(forKey: "\(alias.quotedDatabaseIdentifier).\(softDeletion.key.quotedDatabaseIdentifier)")
        guard let rendered else {
            return live
        }
        return .joined([rendered, live], by: "AND")
    }
}
