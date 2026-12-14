import Foundation
import GRDB

/// A to-many relationship of an entity, as GRDB stores it: by a foreign key on the targets'
/// table (the inverse of their to-one), or by a join table. `@Entity` declares one per
/// `@Relationship var tags: [Tag]`, from its `inverse:` or `join:` argument; the graph reads the
/// targets' identifiers through it, and the queries render their `CollectionMatch` with it.
public struct ToManyRelation<Owner: DatabaseEntity & IdentifiableDatabaseObject, Target: DatabaseEntity & IdentifiableDatabaseObject>: Sendable {

    /// How the targets are found.
    public enum Kind: Sendable {
        /// The targets' rows hold the owner's identifier in the column.
        case foreignKey(column: String)
        /// A join table pairs the owners and the targets.
        case join(JoinTableDefinition)
    }

    /// The relationship name, the property's.
    public let name: String

    /// How the targets are found.
    public let kind: Kind

    /// The order the targets are read in, by their columns; none for the table's order.
    public let ordering: [SortExpression<Target.RootEntity>]

    /// A relationship by the foreign key the targets hold.
    ///
    /// - Parameter name: The relationship name.
    /// - Parameter inverse: The targets' column holding the owner's identifier.
    /// - Parameter orderedBy: The order the targets are read in.
    public init(
        name: String,
        inverse foreignKey: String,
        orderedBy ordering: [Target.Sort] = []
    ) {
        self.name = name
        self.kind = .foreignKey(column: foreignKey)
        self.ordering = ordering.map(\.expression)
    }

    /// A relationship by a join table.
    ///
    /// - Parameter name: The relationship name.
    /// - Parameter join: The join table.
    /// - Parameter ownerKey: Its column holding the owner's identifier, `<ownerTable>Id` by default.
    /// - Parameter targetKey: Its column holding the target's identifier, `<targetTable>Id` by default.
    /// - Parameter orderedBy: The order the targets are read in.
    public init(
        name: String,
        join: String,
        ownerKey: String? = nil,
        targetKey: String? = nil,
        orderedBy ordering: [Target.Sort] = []
    ) {
        self.name = name
        self.kind = .join(JoinTableDefinition(
            name: join,
            ownerTable: Owner.tableName,
            ownerKey: ownerKey ?? Owner.tableName.lowercasedFirst + "Id",
            targetTable: Target.tableName,
            targetKey: targetKey ?? Target.tableName.lowercasedFirst + "Id"
        ))
        self.ordering = ordering.map(\.expression)
    }

    /// The join table, for the schema; `nil` for a relationship by foreign key.
    public var joinTableDefinition: JoinTableDefinition? {
        if case .join(let join) = kind {
            return join
        }
        return nil
    }

    /// The identifiers of the targets of an owner, in the relationship's order.
    func targetIDs(
        ownerID: DatabaseValue,
        registry: EntityRegistry,
        in db: GRDB.Database
    ) throws -> [DatabaseValue] {
        let targetTable = Target.tableName.quotedDatabaseIdentifier
        let targetID = registry.idKey(ofTable: Target.tableName).quotedDatabaseIdentifier
        let order = ordering.isEmpty ? "" : " ORDER BY " + ordering.map { $0.sql(prefix: "") }.joined(separator: ", ")
        switch kind {
            case .foreignKey(let column):
                return try DatabaseValue.fetchAll(db, sql: "SELECT \(targetID) FROM \(targetTable) WHERE \(column.quotedDatabaseIdentifier) = ?\(order)", arguments: [ownerID])
            case .join(let join):
                return try DatabaseValue.fetchAll(db, sql: "SELECT \(targetTable).\(targetID) FROM \(targetTable) JOIN \(join.name.quotedDatabaseIdentifier) ON \(join.name.quotedDatabaseIdentifier).\(join.targetKey.quotedDatabaseIdentifier) = \(targetTable).\(targetID) WHERE \(join.name.quotedDatabaseIdentifier).\(join.ownerKey.quotedDatabaseIdentifier) = ?\(order)", arguments: [ownerID])
        }
    }

    /// The `SELECT` of the targets of the owner a prefix names, narrowed by a condition on the
    /// targets' columns, for the collection matches: `EXISTS (…)` or `(SELECT COUNT(*) …)`.
    ///
    /// - Parameter ownerReference: The SQL naming the owner's identifier (`"note"."id"`).
    /// - Parameter condition: The condition on the targets, `nil` for all of them.
    /// - Parameter selection: What is selected, `1` or `COUNT(*)`.
    public func targetsSubquery(
        ownerReference: String,
        condition: SQLFragment?,
        selecting selection: String,
        registry: EntityRegistry,
        alias: String
    ) -> SQLFragment {
        let targetTable = Target.tableName.quotedDatabaseIdentifier
        let targetID = registry.idKey(ofTable: Target.tableName).quotedDatabaseIdentifier
        let quotedAlias = alias.quotedDatabaseIdentifier
        var sql: String
        switch kind {
            case .foreignKey(let column):
                sql = "SELECT \(selection) FROM \(targetTable) \(quotedAlias) WHERE \(quotedAlias).\(column.quotedDatabaseIdentifier) = \(ownerReference)"
            case .join(let join):
                sql = "SELECT \(selection) FROM \(targetTable) \(quotedAlias) JOIN \(join.name.quotedDatabaseIdentifier) ON \(join.name.quotedDatabaseIdentifier).\(join.targetKey.quotedDatabaseIdentifier) = \(quotedAlias).\(targetID) WHERE \(join.name.quotedDatabaseIdentifier).\(join.ownerKey.quotedDatabaseIdentifier) = \(ownerReference)"
        }
        var arguments = StatementArguments()
        if let condition {
            sql += " AND (\(condition.sql))"
            arguments = condition.arguments
        }
        return SQLFragment(sql, arguments)
    }
}

extension String {
    /// The string with its first letter lowercased: `"Note"` → `"note"`.
    var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}
