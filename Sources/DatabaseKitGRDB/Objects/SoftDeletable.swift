import Foundation
import GRDB

/// An entity whose objects are marked deleted rather than removed, by a Boolean flag or by the
/// date of the deletion (`SoftDeletion`).
///
/// Every fetch built from a typed query leaves them out — `fetch`, `fetchFirst`, `count`,
/// `exists`, `Request`, the batch `deleteAll(matching:)` and `update(matching:)` — unless the
/// query asks for them:
///
/// ```swift
/// extension Entry: SoftDeletable {
///     static var softDeletion: SoftDeletion { .flag("a_deleted") }     // or .date("a_deletedAt")
/// }
///
/// Entry.fetch(matching: .projectId(id), in: context)                     // live entries only
/// Entry.fetch(matching: Entry.Query.projectId(id).withDeleted(), in: context) // all of them
/// Entry.fetch(matching: .deleted(true), in: context)                     // the deleted ones
/// Entry.fetch(id: entryId, in: context)                                  // deleted or not
/// ```
///
/// A query on the identifier (`idKey`) finds deleted objects too: looking an object up by its
/// identifier means that object, whatever its state. Raw SQL is left as written. In a hierarchy,
/// the root adopts the protocol and its sub-entities inherit it.
///
public protocol SoftDeletable: DatabaseObject {
    /// The attribute marking an object deleted.
    static var softDeletion: SoftDeletion { get }
}

/// How a `SoftDeletable` entity marks its objects deleted.
public enum SoftDeletion: Sendable, Hashable {

    /// A Boolean attribute, `true` once deleted; a missing flag counts as live.
    case flag(String)

    /// A date attribute, the date of the deletion; `nil` while live.
    case date(String)

    /// The storage key of the attribute.
    public var key: String {
        switch self {
            case .flag(let key), .date(let key):
                return key
        }
    }

    /// The condition matching the objects not marked deleted, on a qualified column.
    func liveFragment(forKey key: String) -> SQLFragment {
        switch self {
            case .flag:
                return SQLFragment("(\(key) IS NULL OR \(key) = 0)")
            case .date:
                return SQLFragment("\(key) IS NULL")
        }
    }

    /// The condition matching the objects marked deleted, on a qualified column.
    func deletedFragment(forKey key: String) -> SQLFragment {
        switch self {
            case .flag:
                return SQLFragment("\(key) = 1")
            case .date:
                return SQLFragment("\(key) IS NOT NULL")
        }
    }
}

extension SoftDeletable {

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

    /// The object, `nil` when it is marked deleted.
    public var nilIfSoftDeleted: Self? {
        isSoftDeleted ? nil : self
    }
}

extension Sequence where Element: SoftDeletable {
    /// The objects not marked deleted, in order.
    public func removingSoftDeleted() -> [Element] {
        filter { !$0.isSoftDeleted }
    }
}

extension DatabaseQuery where Root: SoftDeletable {

    /// The same query, the objects marked deleted included.
    public func withDeleted() -> Self {
        .init(expression.includingSoftDeleted())
    }

    /// The objects marked deleted (`true`) or not (`false`), a missing flag counting as not.
    public static func deleted(_ isDeleted: Bool) -> Self {
        let softDeletion = Root.softDeletion
        let render: (String) -> SQLFragment
        if isDeleted {
            render = { key in softDeletion.deletedFragment(forKey: key) }
        }
        else {
            render = { key in softDeletion.liveFragment(forKey: key) }
        }
        let node = QueryExpression<Root>.Node.leaf(key: softDeletion.key, render: render)
        return Self(QueryExpression<Root>(node, includesSoftDeleted: true))
    }

    /// The objects marked deleted in a date range — before a purge, say. Matches nothing on a
    /// `.flag` entity, which doesn't record when.
    public static func deleted(_ match: Match<Date>) -> Self {
        guard case .date(let key) = Root.softDeletion else {
            return Self(QueryExpression<Root>(.raw(.false), includesSoftDeleted: true))
        }
        return Self(QueryExpression<Root>.match(key, match).includingSoftDeleted())
    }
}

extension DatabaseObject {

    /// The condition a typed query fetches with, on the table an alias names: the query's, and —
    /// for a `SoftDeletable` entity, unless the query asks for them or names an identifier — the
    /// soft-deleted objects left out.
    static func filteredFragment(_ query: Query?, alias: String, registry: EntityRegistry) -> SQLFragment? {
        let rendered = query.map { $0.expression.fragment(alias: alias, registry: registry) }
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
