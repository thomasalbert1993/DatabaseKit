import Foundation
import GRDB

extension SQLFragment: RawCondition {
}

/// A to-many relationship with its owner and target types erased: what the query renderer finds
/// under a storage key in the owner's `toManyRelations`.
public protocol AnyToManyRelation: Sendable {

    /// The relationship name, the property's.
    var name: String { get }

    /// The table of the targets.
    var targetTableName: String { get }

    /// The join table the relationship declares, `nil` for a foreign key or an inverse.
    var joinTableDefinition: JoinTableDefinition? { get }

    /// The storage key of the targets' relationship back, for a relationship by inverse.
    var inverseKey: String? { get }

    /// The to-many relationships of the targets, by storage key: what an inverse resolves on.
    var targetToManyRelations: [String: any AnyToManyRelation] { get }

    /// The `SELECT` of the targets of the owner a reference names, narrowed by a condition on the
    /// targets' columns, for the collection matches: `EXISTS (…)` or `(SELECT COUNT(*) …)`.
    func targetsSubquery(
        ownerReference: String,
        condition: SQLFragment?,
        selecting selection: String,
        registry: EntityRegistry,
        alias: String
    ) -> SQLFragment
}

extension ToManyRelation: AnyToManyRelation {

    public var targetTableName: String {
        Target.tableName
    }

    public var targetToManyRelations: [String: any AnyToManyRelation] {
        Target.toManyRelations
    }
}

/// The aliases of the tables a query names, each one distinct: `note_`, `tag_`, `tag_2`…
struct AliasCounter {
    private var counts: [String: Int] = [:]

    /// A new alias for a table.
    mutating func next(for table: String) -> String {
        let count = counts[table, default: 0] + 1
        counts[table] = count
        return count == 1 ? table.lowercasedFirst + "_" : table.lowercasedFirst + "_\(count)"
    }
}

extension MatchComparison {

    /// The SQL operator: the raw values spell the predicate format's (`==`).
    var sqlOperator: String {
        switch self {
            case .equal: "="
            case .notEqual: "!="
            case .lessThan: "<"
            case .lessOrEqual: "<="
            case .greaterThan: ">"
            case .greaterOrEqual: ">="
        }
    }
}

extension MatchKind {

    /// The SQL fragment for the column a qualified name designates (`"note"."a_text"`).
    func fragment(forKey key: String) -> SQLFragment {
        switch self {
            case .compare(let comparison, let value):
                let constant = SQLFragment.constant(value)
                if constant.sql == "NULL" {
                    // `= NULL` is never true: a comparison with a missing value is a null check
                    return SQLFragment("\(key) \(comparison == .equal ? "IS" : "IS NOT") NULL")
                }
                return SQLFragment("\(key) \(comparison.sqlOperator) \(constant.sql)", constant.arguments)
            case .between(let lower, let upper):
                return SQLFragment("\(key) BETWEEN ? AND ?", [DatabaseValue.storage(lower), DatabaseValue.storage(upper)])
            case .membership(let values, let negated):
                guard !values.isEmpty else {
                    return negated ? .true : .false
                }
                let placeholders = Array(repeating: "?", count: values.count).joined(separator: ", ")
                return SQLFragment("\(negated ? "NOT " : "")\(key) IN (\(placeholders))", StatementArguments(values.map { DatabaseValue.storage($0) }))
            case .text(let textOperator, let text, let options):
                return Self.textFragment(key, textOperator, text, options)
            case .null(let isNil, let nilStorage):
                // A type storing its absence as a value is missing when the column holds it.
                if let nilStorage {
                    let constant = SQLFragment.constant(nilStorage)
                    return SQLFragment("\(key) \(isNil ? "=" : "!=") \(constant.sql)", constant.arguments)
                }
                return SQLFragment("\(key) IS \(isNil ? "" : "NOT ")NULL")
        }
    }

    /// The text operators, case- and diacritic-sensitive unless asked otherwise, as Core Data's `[cd]`: both sides
    /// folded by the function the database registers (`DATABASEKIT_FOLD`, see `Database.foldFunction`), the value
    /// here with the same folding. The lengths are SQLite's, in Unicode scalars.
    private static func textFragment(_ key: String, _ textOperator: MatchTextOperator, _ text: String, _ options: TextOptions) -> SQLFragment {
        let folding = TextFolding(options)
        let column = folding.isEmpty ? key : "DATABASEKIT_FOLD(\(key), \(folding.rawValue))"
        let value = folding.fold(text)
        switch textOperator {
            case .contains:
                return SQLFragment("instr(\(column), ?) > 0", [value])
            case .hasPrefix:
                return SQLFragment("substr(\(column), 1, ?) = ?", [value.unicodeScalars.count, value])
            case .hasSuffix:
                return SQLFragment("substr(\(column), -?) = ?", [value.unicodeScalars.count, value])
            case .like:
                // `*` and `?` as wildcards: `GLOB`'s own, on the folded sides
                return SQLFragment("\(column) GLOB ?", [value])
            case .matches:
                // The regular expression function the database registers (see `Database`): the case ignored by the
                // expression (folding it would change its escapes, `\D` to `\d`), the diacritics by folding
                let diacritics = folding.intersection(.diacriticInsensitive)
                let folded = diacritics.isEmpty ? key : "DATABASEKIT_FOLD(\(key), \(diacritics.rawValue))"
                let pattern = diacritics.fold(text)
                return SQLFragment("DATABASEKIT_REGEXP(?, \(folded))", [folding.contains(.caseInsensitive) ? "(?i)" + pattern : pattern])
        }
    }
}

/// The foldings of a text compared with options (see `TextOptions`): what `DATABASEKIT_FOLD` and the values compared
/// with it ignore.
struct TextFolding: OptionSet, Sendable {

    let rawValue: Int

    /// The case ignored.
    static let caseInsensitive = TextFolding(rawValue: 1 << 0)

    /// The diacritics ignored.
    static let diacriticInsensitive = TextFolding(rawValue: 1 << 1)

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The foldings of some text options.
    init(_ options: TextOptions) {
        var folding = TextFolding()
        if options.contains(.caseInsensitive) { folding.insert(.caseInsensitive) }
        if options.contains(.diacriticInsensitive) { folding.insert(.diacriticInsensitive) }
        self = folding
    }

    /// A text folded: its case and diacritics removed as asked, as Foundation folds them on every platform.
    func fold(_ text: String) -> String {
        var options = String.CompareOptions()
        if contains(.caseInsensitive) { options.insert(.caseInsensitive) }
        if contains(.diacriticInsensitive) { options.insert(.diacriticInsensitive) }
        return options.isEmpty ? text : text.folding(options: options, locale: nil)
    }
}

extension SoftDeletion {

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

extension QueryNode {

    /// The SQL of the node on the table an alias names.
    ///
    /// - Parameter entity: The entity the node is on, whose relationships the collections read.
    /// - Parameter alias: The alias of the entity's table in the statement.
    /// - Parameter registry: The schema's entities, for the relationships' tables.
    /// - Parameter aliases: The aliases given so far, for the subqueries'.
    func fragment(entity: DatabaseEntity.Type, alias: String, registry: EntityRegistry, aliases: inout AliasCounter) -> SQLFragment {
        func column(_ key: String) -> String {
            "\(alias.quotedDatabaseIdentifier).\(key.quotedDatabaseIdentifier)"
        }
        switch self {
            case .leaf(let key, let match):
                return match.fragment(forKey: column(key))
            case .relation(let key, let target, let inner):
                guard let target = target as? DatabaseEntity.Type else {
                    preconditionFailure("A relationship query on \(entity) (\(key)) names no target entity: build it with `.relation(_:_:_:)`.")
                }
                let targetAlias = aliases.next(for: target.tableName)
                let condition = inner.fragment(entity: target, alias: targetAlias, registry: registry, aliases: &aliases)
                let idKey = registry.idKey(ofTable: target.tableName)
                return SQLFragment(
                    "\(column(key)) IN (SELECT \(targetAlias.quotedDatabaseIdentifier).\(idKey.quotedDatabaseIdentifier) FROM \(target.tableName.quotedDatabaseIdentifier) \(targetAlias.quotedDatabaseIdentifier) WHERE \(condition.sql))",
                    condition.arguments
                )
            case .collection(let key, let element, let kind):
                guard let relation = entity.toManyRelations[key], let element = element as? DatabaseEntity.Type else {
                    preconditionFailure("\(entity) declares no to-many relationship stored under \(key).")
                }
                let targetAlias = aliases.next(for: relation.targetTableName)
                let ownerReference = column(registry.idKey(ofTable: entity.tableName))
                switch kind {
                    case .any(let inner):
                        let condition = inner.fragment(entity: element, alias: targetAlias, registry: registry, aliases: &aliases)
                        let subquery = relation.targetsSubquery(ownerReference: ownerReference, condition: condition, selecting: "1", registry: registry, alias: targetAlias)
                        return SQLFragment("EXISTS (\(subquery.sql))", subquery.arguments)
                    case .none(let inner):
                        let condition = inner.fragment(entity: element, alias: targetAlias, registry: registry, aliases: &aliases)
                        let subquery = relation.targetsSubquery(ownerReference: ownerReference, condition: condition, selecting: "1", registry: registry, alias: targetAlias)
                        return SQLFragment("NOT EXISTS (\(subquery.sql))", subquery.arguments)
                    case .count(let match):
                        let subquery = relation.targetsSubquery(ownerReference: ownerReference, condition: nil, selecting: "COUNT(*)", registry: registry, alias: targetAlias)
                        let comparison = match.fragment(forKey: "(\(subquery.sql))")
                        return SQLFragment(comparison.sql, subquery.arguments + comparison.arguments)
                }
            case .softDeletion(let key, let deletion, let isDeleted):
                return isDeleted ? deletion.deletedFragment(forKey: column(key)) : deletion.liveFragment(forKey: column(key))
            case .and(let nodes):
                return .joined(nodes.map { $0.fragment(entity: entity, alias: alias, registry: registry, aliases: &aliases) }, by: "AND")
            case .or(let nodes):
                return .joined(nodes.map { $0.fragment(entity: entity, alias: alias, registry: registry, aliases: &aliases) }, by: "OR")
            case .not(let node):
                let inner = node.fragment(entity: entity, alias: alias, registry: registry, aliases: &aliases)
                return SQLFragment("NOT (\(inner.sql))", inner.arguments)
            case .all:
                return .true
            case .none:
                return .false
            case .raw(let condition):
                guard let fragment = condition as? SQLFragment else {
                    preconditionFailure("A raw condition of another engine can't be rendered as SQL: \(condition)")
                }
                return fragment
        }
    }
}

extension QueryExpression {

    /// A hand-written condition on the table's columns, for what the typed members can't express:
    /// `QueryExpression(unsafeSQL: "a_text LIKE ?", ["%x%"])`. The columns are the caller's
    /// responsibility, unqualified; the expression can't be traversed through a relationship.
    public init(unsafeSQL sql: String, _ arguments: StatementArguments = StatementArguments()) {
        self.init(.raw(SQLFragment(sql, arguments)))
    }
}

extension QueryExpression {

    /// The SQL of the expression on the table an alias names.
    ///
    /// - Parameter entity: The queried entity, whose relationships the collections read.
    /// - Parameter alias: The alias of the queried table.
    /// - Parameter registry: The schema's entities, for the relationships' tables.
    public func fragment(entity: DatabaseEntity.Type, alias: String, registry: EntityRegistry) -> SQLFragment {
        var aliases = AliasCounter()
        _ = aliases.next(for: alias)
        return node.fragment(entity: entity, alias: alias, registry: registry, aliases: &aliases)
    }
}

extension DatabaseQuery {

    /// A hand-written condition on the table's columns, for what the typed members can't express.
    public init(unsafeSQL sql: String, _ arguments: StatementArguments = StatementArguments()) {
        self.init(QueryExpression(unsafeSQL: sql, arguments))
    }
}

extension DatabaseQuery where Root: DatabaseEntity & IdentifiableDatabaseObject {

    /// The SQL of the query on the entity's table, the table named by its alias.
    public func fragment(alias: String = Root.tableName, in context: DatabaseContext<Root.Schema>) -> SQLFragment {
        expression.fragment(entity: Root.self, alias: alias, registry: context.graph.registry)
    }
}
