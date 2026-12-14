import Foundation
import GRDB

/// A condition on a to-many relationship.
///
/// ```swift
/// Folder.fetchOrEmpty(matching: .items(.any(.isDone(false))), in: context)
/// Folder.fetchOrEmpty(matching: .items(.count(.greaterThan(3))), in: context)
/// ```
///
public struct CollectionMatch<Element: DatabaseObject> {

    enum Kind {
        case any(QueryExpression<Element.RootEntity>)
        case none(QueryExpression<Element.RootEntity>)
        case count(Match<Int>)
    }

    let kind: Kind

    /// At least one related object matches the query.
    public static func any(_ query: Element.Query) -> Self {
        .init(kind: .any(query.expression))
    }

    /// No related object matches the query.
    public static func none(_ query: Element.Query) -> Self {
        .init(kind: .none(query.expression))
    }

    /// The number of related objects matches.
    public static func count(_ match: Match<Int>) -> Self {
        .init(kind: .count(match))
    }

    /// The relationship is empty.
    public static var isEmpty: Self {
        .count(.equal(0))
    }

    /// The relationship has at least one object.
    public static var isNotEmpty: Self {
        .count(.greaterThan(0))
    }

    /// The SQL fragment for the relationship of the owner an alias names: a correlated subquery
    /// on the targets.
    func fragment<Owner: DatabaseObject>(
        relation: ToManyRelation<Owner, Element>,
        ownerAlias: String,
        registry: EntityRegistry,
        aliases: inout AliasCounter
    ) -> SQLFragment {
        let targetAlias = aliases.next(for: Element.tableName)
        let ownerReference = "\(ownerAlias.quotedDatabaseIdentifier).\(registry.idKey(ofTable: Owner.tableName).quotedDatabaseIdentifier)"
        switch kind {
            case .any(let expression):
                let inner = expression.fragment(alias: targetAlias, registry: registry, aliases: &aliases)
                let subquery = relation.targetsSubquery(ownerReference: ownerReference, condition: inner, selecting: "1", registry: registry, alias: targetAlias)
                return SQLFragment("EXISTS (\(subquery.sql))", subquery.arguments)
            case .none(let expression):
                let inner = expression.fragment(alias: targetAlias, registry: registry, aliases: &aliases)
                let subquery = relation.targetsSubquery(ownerReference: ownerReference, condition: inner, selecting: "1", registry: registry, alias: targetAlias)
                return SQLFragment("NOT EXISTS (\(subquery.sql))", subquery.arguments)
            case .count(let match):
                let subquery = relation.targetsSubquery(ownerReference: ownerReference, condition: nil, selecting: "COUNT(*)", registry: registry, alias: targetAlias)
                let comparison = match.fragment(forKey: "(\(subquery.sql))")
                return SQLFragment(comparison.sql, subquery.arguments + comparison.arguments)
        }
    }
}

/// The aliases of the tables a query names, each one distinct: `note`, `tag1`, `tag2`…
struct AliasCounter {
    private var counts: [String: Int] = [:]

    /// A new alias for a table.
    mutating func next(for table: String) -> String {
        let count = counts[table, default: 0] + 1
        counts[table] = count
        return count == 1 ? table.lowercasedFirst + "_" : table.lowercasedFirst + "_\(count)"
    }
}
