import Foundation
import GRDB

/// A to-many relationship of an entity, as GRDB stores it: by a foreign key on the targets'
/// table (the inverse of their to-one), or by a join table. `@Entity` declares one per
/// `@Relationship var tags: [Tag]`, from its `inverse:`, `inverseKey:` or `join:` argument; the
/// graph reads the targets' identifiers through it, and the queries render their
/// `CollectionMatch` with it.
public struct ToManyRelation<Owner: DatabaseEntity & IdentifiableDatabaseObject, Target: DatabaseEntity & IdentifiableDatabaseObject>: Sendable {

    /// How the targets are found.
    public enum Kind: Sendable {
        /// The targets' rows hold the owner's identifier in the column.
        case foreignKey(column: String)
        /// A join table pairs the owners and the targets.
        case join(JoinTableDefinition)
        /// The targets' relationship back, by its storage key: their to-one (a foreign key) or
        /// their many-to-many (its join table, the keys swapped). Resolved when read, the
        /// targets' relations being declared by then.
        case inverse(key: String)
    }

    /// The relationship name, the property's.
    public let name: String

    /// How the targets are found, as declared.
    public let kind: Kind

    /// The order the targets are read in, by their columns; none for the table's order.
    public let ordering: [SortExpression<Target.RootEntity>]

    /// A relationship by the targets' relationship back: their to-one's column holding the
    /// owner's identifier, or their many-to-many's join table.
    ///
    /// - Parameter name: The relationship name.
    /// - Parameter inverse: The storage key of the targets' relationship back.
    /// - Parameter orderedBy: The order the targets are read in.
    public init(
        name: String,
        inverse key: String,
        orderedBy ordering: [Target.Sort] = []
    ) {
        self.name = name
        self.kind = .inverse(key: key)
        self.ordering = ordering.map(\.expression)
    }

    /// A relationship by a join table.
    ///
    /// - Parameter name: The relationship name.
    /// - Parameter join: The join table.
    /// - Parameter ownerKey: Its column holding the owner's identifier, `<ownerTable>Id` by
    ///   default, `ownerId` when the targets are of the owner's table.
    /// - Parameter targetKey: Its column holding the target's identifier, `<targetTable>Id` by
    ///   default, `targetId` when the targets are of the owner's table.
    /// - Parameter orderedBy: The order the targets are read in.
    public init(
        name: String,
        join: String,
        ownerKey: String? = nil,
        targetKey: String? = nil,
        orderedBy ordering: [Target.Sort] = []
    ) {
        self.name = name
        let isReflexive = Owner.tableName == Target.tableName
        self.kind = .join(JoinTableDefinition(
            name: join,
            ownerTable: Owner.tableName,
            ownerKey: ownerKey ?? (isReflexive ? "ownerId" : Owner.tableName.lowercasedFirst + "Id"),
            targetTable: Target.tableName,
            targetKey: targetKey ?? (isReflexive ? "targetId" : Target.tableName.lowercasedFirst + "Id")
        ))
        self.ordering = ordering.map(\.expression)
    }

    /// How the targets are found, an inverse resolved on the targets' relations: a foreign key
    /// when the key names none of their to-many relationships, else their join table the other
    /// way round.
    public var resolvedKind: Kind {
        guard case .inverse(let key) = kind else {
            return kind
        }
        guard let join = Target.toManyRelations[key]?.joinTableDefinition else {
            return .foreignKey(column: key)
        }
        return .join(JoinTableDefinition(
            name: join.name,
            ownerTable: join.targetTable,
            ownerKey: join.targetKey,
            targetTable: join.ownerTable,
            targetKey: join.ownerKey
        ))
    }

    /// The join table the relationship declares, for the schema; `nil` for a relationship by
    /// foreign key or by inverse (the targets' declares the table).
    public var joinTableDefinition: JoinTableDefinition? {
        if case .join(let join) = kind {
            return join
        }
        return nil
    }

    /// The storage key of the targets' relationship back, for a relationship by inverse.
    public var inverseKey: String? {
        if case .inverse(let key) = kind {
            return key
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
        switch resolvedKind {
            case .foreignKey(let column):
                return try DatabaseValue.fetchAll(db, sql: "SELECT \(targetID) FROM \(targetTable) WHERE \(column.quotedDatabaseIdentifier) = ?\(order)", arguments: [ownerID])
            case .join(let join):
                return try DatabaseValue.fetchAll(db, sql: "SELECT \(targetTable).\(targetID) FROM \(targetTable) JOIN \(join.name.quotedDatabaseIdentifier) ON \(join.name.quotedDatabaseIdentifier).\(join.targetKey.quotedDatabaseIdentifier) = \(targetTable).\(targetID) WHERE \(join.name.quotedDatabaseIdentifier).\(join.ownerKey.quotedDatabaseIdentifier) = ?\(order)", arguments: [ownerID])
            case .inverse:
                preconditionFailure("An inverse resolves to a foreign key or a join")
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
        switch resolvedKind {
            case .foreignKey(let column):
                sql = "SELECT \(selection) FROM \(targetTable) \(quotedAlias) WHERE \(quotedAlias).\(column.quotedDatabaseIdentifier) = \(ownerReference)"
            case .join(let join):
                sql = "SELECT \(selection) FROM \(targetTable) \(quotedAlias) JOIN \(join.name.quotedDatabaseIdentifier) ON \(join.name.quotedDatabaseIdentifier).\(join.targetKey.quotedDatabaseIdentifier) = \(quotedAlias).\(targetID) WHERE \(join.name.quotedDatabaseIdentifier).\(join.ownerKey.quotedDatabaseIdentifier) = \(ownerReference)"
            case .inverse:
                preconditionFailure("An inverse resolves to a foreign key or a join")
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
