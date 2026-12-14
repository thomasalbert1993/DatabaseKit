import Foundation
import GRDB

/// A predicate over an entity, kept structured so that it renders to SQL on the table a query
/// names, and through its relationships as correlated subqueries.
///
/// Entities don't expose this type directly: their nested `Query` wraps one and offers the typed
/// members. Everything renders to a `SQLFragment` through `fragment(alias:)`.
///
public struct QueryExpression<Root> {

    indirect enum Node {
        /// A condition on the attribute at `key`, rendered by `render` once the column is qualified.
        case leaf(key: String, render: (String) -> SQLFragment)
        /// A condition on a to-one relationship, as a query on the target entity: the column
        /// holds a target identifier matching it.
        case relation(key: String, target: any DatabaseObject.Type, render: (_ alias: String, _ registry: EntityRegistry, _ aliases: inout AliasCounter) -> SQLFragment)
        /// A condition on a to-many relationship, a correlated subquery.
        case collection(name: String, render: (_ ownerAlias: String, _ registry: EntityRegistry, _ aliases: inout AliasCounter) -> SQLFragment)
        case and([Node])
        case or([Node])
        case not(Node)
        case all
        /// A hand-written condition, on the table's own columns.
        case raw(SQLFragment)
    }

    let node: Node

    /// Whether the expression asks for the soft-deleted objects too (`withDeleted()`,
    /// `deleted(_:)`), which turns off the filter of `SoftDeletable` entities. Kept by `&&`, `||`
    /// and `!`; not carried through a relationship, the filter being the queried entity's.
    let includesSoftDeleted: Bool

    init(_ node: Node, includesSoftDeleted: Bool = false) {
        self.node = node
        self.includesSoftDeleted = includesSoftDeleted
    }


    //-------------------
    // MARK: Building
    //-------------------

    /// A condition on an attribute.
    public static func match<Value>(_ key: String, _ match: Match<Value>) -> Self {
        .init(.leaf(key: key, render: match.fragment(forKey:)))
    }

    /// A condition on a to-many relationship.
    public static func collection<Owner: DatabaseObject, Element: DatabaseObject>(_ relation: ToManyRelation<Owner, Element>, _ match: CollectionMatch<Element>) -> Self {
        .init(.collection(name: relation.name, render: { ownerAlias, registry, aliases in
            match.fragment(relation: relation, ownerAlias: ownerAlias, registry: registry, aliases: &aliases)
        }))
    }

    /// A condition on a to-one relationship, expressed as a query of the related entity: the
    /// column under `key` holds the identifier of a target matching it.
    public static func relation<Target: DatabaseObject>(_ key: String, _ target: Target.Type, _ query: QueryExpression<Target.RootEntity>) -> Self {
        .init(.relation(key: key, target: target, render: { alias, registry, aliases in
            let targetAlias = aliases.next(for: Target.tableName)
            let inner = query.fragment(alias: targetAlias, registry: registry, aliases: &aliases)
            let idKey = registry.idKey(ofTable: Target.tableName)
            return SQLFragment(
                "\(alias.quotedDatabaseIdentifier).\(key.quotedDatabaseIdentifier) IN (SELECT \(targetAlias.quotedDatabaseIdentifier).\(idKey.quotedDatabaseIdentifier) FROM \(Target.tableName.quotedDatabaseIdentifier) \(targetAlias.quotedDatabaseIdentifier) WHERE \(inner.sql))",
                inner.arguments
            )
        }))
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
    func includingSoftDeleted() -> Self {
        .init(node, includesSoftDeleted: true)
    }

    /// Whether a condition of the expression is on the attribute at `key`, outside relationships.
    func mentions(key: String) -> Bool {
        node.mentions(key: key)
    }

    /// A hand-written condition on the table's columns, for what the typed members can't express:
    /// `QueryExpression(unsafeSQL: "a_text LIKE ?", ["%x%"])`. The columns are the caller's
    /// responsibility, unqualified; the expression can't be traversed through a relationship.
    public init(unsafeSQL sql: String, _ arguments: StatementArguments = StatementArguments()) {
        self.init(.raw(SQLFragment(sql, arguments)))
    }


    //-------------------
    // MARK: Rendering
    //-------------------

    /// The SQL of the expression on the table an alias names.
    ///
    /// - Parameter alias: The alias of the queried table.
    /// - Parameter registry: The schema's entities, for the relationships' tables.
    public func fragment(alias: String, registry: EntityRegistry) -> SQLFragment {
        var aliases = AliasCounter()
        _ = aliases.next(for: alias)
        return fragment(alias: alias, registry: registry, aliases: &aliases)
    }

    func fragment(alias: String, registry: EntityRegistry, aliases: inout AliasCounter) -> SQLFragment {
        node.fragment(alias: alias, registry: registry, aliases: &aliases)
    }
}

extension QueryExpression.Node {

    func mentions(key: String) -> Bool {
        switch self {
            case .leaf(let leafKey, _), .relation(let leafKey, _, _):
                return leafKey == key
            case .and(let nodes), .or(let nodes):
                return nodes.contains { $0.mentions(key: key) }
            case .not(let node):
                return node.mentions(key: key)
            case .all, .raw, .collection:
                return false
        }
    }

    func fragment(alias: String, registry: EntityRegistry, aliases: inout AliasCounter) -> SQLFragment {
        switch self {
            case .leaf(let key, let render):
                return render("\(alias.quotedDatabaseIdentifier).\(key.quotedDatabaseIdentifier)")
            case .relation(_, _, let render):
                return render(alias, registry, &aliases)
            case .collection(_, let render):
                return render(alias, registry, &aliases)
            case .and(let nodes):
                return .joined(nodes.map { $0.fragment(alias: alias, registry: registry, aliases: &aliases) }, by: "AND")
            case .or(let nodes):
                return .joined(nodes.map { $0.fragment(alias: alias, registry: registry, aliases: &aliases) }, by: "OR")
            case .not(let node):
                let inner = node.fragment(alias: alias, registry: registry, aliases: &aliases)
                return SQLFragment("NOT (\(inner.sql))", inner.arguments)
            case .all:
                return .true
            case .raw(let fragment):
                return fragment
        }
    }
}
