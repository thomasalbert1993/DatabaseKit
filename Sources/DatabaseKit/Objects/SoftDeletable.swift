import Foundation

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
/// identifier means that object, whatever its state. Raw predicates and SQL are left as written.
/// In a hierarchy, the root adopts the protocol and its sub-entities inherit it.
///
public protocol SoftDeletable: DatabaseObject {

    /// The attribute marking an object deleted.
    static var softDeletion: SoftDeletion { get }

    /// Whether the object is marked deleted. The engine reads the mark.
    var isSoftDeleted: Bool { get }

    /// When the object was marked deleted: the deletion date of a `.date` entity, `nil` for a
    /// live object or a `.flag` entity, which doesn't record it. The engine reads the mark.
    var softDeletionDate: Date? { get }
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
}

extension SoftDeletable {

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
        return Self(QueryExpression<Root>(.softDeletion(key: softDeletion.key, deletion: softDeletion, isDeleted: isDeleted), includesSoftDeleted: true))
    }

    /// The objects marked deleted in a date range — before a purge, say. Matches nothing on a
    /// `.flag` entity, which doesn't record when.
    public static func deleted(_ match: Match<Date>) -> Self {
        guard case .date(let key) = Root.softDeletion else {
            return Self(QueryExpression<Root>(.none, includesSoftDeleted: true))
        }
        return Self(QueryExpression<Root>.match(key, match).includingSoftDeleted())
    }
}
