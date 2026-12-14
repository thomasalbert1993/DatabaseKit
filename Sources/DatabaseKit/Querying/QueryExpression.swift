import Foundation

/// A hand-written condition an engine renders as is: a predicate format for Core Data, SQL for
/// GRDB. The engines conform their fragment types; the core only carries it.
public protocol RawCondition {
}

/// A comparison operator.
public enum MatchComparison: String, Codable, Sendable, CaseIterable {
    case equal = "=="
    case notEqual = "!="
    case lessThan = "<"
    case lessOrEqual = "<="
    case greaterThan = ">"
    case greaterOrEqual = ">="
}

/// A text operator.
public enum MatchTextOperator: String, Codable, Sendable, CaseIterable {
    case contains = "CONTAINS"
    case hasPrefix = "BEGINSWITH"
    case hasSuffix = "ENDSWITH"
    case like = "LIKE"
    case matches = "MATCHES"
}

/// A condition on one column, its values in their stored form (see `StorageConvertible`): what
/// the engines render, the value type erased.
public enum MatchKind {
    case compare(MatchComparison, Any?)
    case between(Any?, Any?)
    case membership([Any?], negated: Bool)
    case text(MatchTextOperator, String, TextOptions)
    /// A null check; `nilStorage` is the value a type storing its absence as a value writes
    /// (`NilStorageConvertible`), compared instead of `nil` when given.
    case null(isNil: Bool, nilStorage: Any?)
}

/// A condition on a to-many relationship, its element's query type erased.
public enum CollectionKind {
    /// At least one related object matches.
    case any(QueryNode)
    /// No related object matches.
    case none(QueryNode)
    /// The number of related objects matches.
    case count(MatchKind)
}

/// The tree of a query: what both engines render, each in its own language.
public indirect enum QueryNode {
    /// A condition on the column at `key`.
    case leaf(key: String, match: MatchKind)
    /// A condition on a to-one relationship, as a query on the related entity: the column at `key`
    /// names a target matching `inner`. The target type is given when the engine needs it (GRDB
    /// selects from its table); Core Data re-roots the inner keys under `key`.
    case relation(key: String, target: (any DatabaseObject.Type)?, inner: QueryNode)
    /// A condition on a to-many relationship stored under `key`, on its elements.
    case collection(key: String, element: any DatabaseObject.Type, kind: CollectionKind)
    /// The soft-deletion mark of a `SoftDeletable` entity: its objects marked deleted, or the
    /// live ones.
    case softDeletion(key: String, deletion: SoftDeletion, isDeleted: Bool)
    case and([QueryNode])
    case or([QueryNode])
    case not(QueryNode)
    /// Matches everything.
    case all
    /// Matches nothing.
    case none
    /// A hand-written condition. It cannot be traversed through a relationship.
    case raw(any RawCondition)

    /// Whether a condition of the node is on the column at `key`, outside the relationships'
    /// targets.
    public func mentions(key: String) -> Bool {
        switch self {
            case .leaf(let leafKey, _), .relation(let leafKey, _, _):
                return leafKey == key
            case .and(let nodes), .or(let nodes):
                return nodes.contains { $0.mentions(key: key) }
            case .not(let node):
                return node.mentions(key: key)
            case .all, .none, .raw, .collection, .softDeletion:
                return false
        }
    }
}

/// A predicate over an entity, kept structured so that each engine renders it in its own
/// language: an `NSPredicate` for Core Data, SQL for GRDB.
///
/// Entities don't expose this type directly: their nested `Query` wraps one and offers the typed
/// members.
///
public struct QueryExpression<Root> {

    /// The tree.
    public let node: QueryNode

    /// Whether the expression asks for the soft-deleted objects too (`withDeleted()`,
    /// `deleted(_:)`), which turns off the filter of `SoftDeletable` entities. Kept by `&&`, `||`
    /// and `!`; not carried through a relationship, the filter being the queried entity's.
    public let includesSoftDeleted: Bool

    /// Wraps a tree.
    public init(_ node: QueryNode, includesSoftDeleted: Bool = false) {
        self.node = node
        self.includesSoftDeleted = includesSoftDeleted
    }


    //-------------------
    // MARK: Building
    //-------------------

    /// A condition on an attribute.
    public static func match<Value>(_ key: String, _ match: Match<Value>) -> Self {
        .init(.leaf(key: key, match: match.erased))
    }

    /// A condition on a to-many relationship stored under `key`.
    public static func collection<Element>(_ key: String, _ match: CollectionMatch<Element>) -> Self {
        .init(.collection(key: key, element: Element.self, kind: match.erased))
    }

    /// A condition on a to-one relationship, expressed as a query of the related entity:
    /// `.folder(.name("x"))` matches the objects whose folder is named `x`.
    public static func relation<Target>(_ key: String, _ query: QueryExpression<Target>) -> Self {
        .init(.relation(key: key, target: nil, inner: query.node))
    }

    /// A condition on a to-one relationship, the target entity named: the engines that select
    /// from the target's table need it.
    public static func relation<Target: DatabaseObject>(_ key: String, _ target: Target.Type, _ query: QueryExpression<Target.RootEntity>) -> Self {
        .init(.relation(key: key, target: target, inner: query.node))
    }

    /// Matches everything.
    public static var all: Self {
        .init(.all)
    }

    public static func and(_ lhs: Self, _ rhs: Self) -> Self {
        .init(.and([lhs.node, rhs.node]), includesSoftDeleted: lhs.includesSoftDeleted || rhs.includesSoftDeleted)
    }

    public static func or(_ lhs: Self, _ rhs: Self) -> Self {
        .init(.or([lhs.node, rhs.node]), includesSoftDeleted: lhs.includesSoftDeleted || rhs.includesSoftDeleted)
    }

    public static func not(_ expression: Self) -> Self {
        .init(.not(expression.node), includesSoftDeleted: expression.includesSoftDeleted)
    }

    /// The same expression, asking for the soft-deleted objects too.
    public func includingSoftDeleted() -> Self {
        .init(node, includesSoftDeleted: true)
    }

    /// Whether a condition of the expression is on the attribute at `key`, outside relationships.
    public func mentions(key: String) -> Bool {
        node.mentions(key: key)
    }
}
