import Foundation
import GRDB

/// A schema over SQLite tables derived from its entities: the `GRDBSchema` of a `Database` of this engine.
///
/// A schema ties together a `Database`, its contexts and its entities at the type level: a
/// `DatabaseContext<Schema>` can only be handed to entities whose `Schema` matches, so contexts of
/// two different stores can never be mixed by accident.
///
/// ```swift
/// enum LibrarySchema: GRDBSchema {
///     static let entities: [DatabaseEntity.Type] = [Note.self, Tag.self]
/// }
/// ```
///
/// The tables are created from the entities' columns by the first migration (`migrate(_:)`), in
/// the order of `entities` — a referenced table before its referencing ones. Later migrations
/// are the schema's own: override `migrate(_:)` and register them after the first.
public protocol GRDBSchema: DatabaseSchema {

    /// Every entity of the schema, the sub-entities included, in the order their rows are
    /// inserted (a referenced table before its referencing ones).
    static var entities: [DatabaseEntity.Type] { get }

    /// Registers the migrations. The default registers `"v1"`, creating every table and join
    /// table from the entities.
    static func migrate(_ migrator: inout DatabaseMigrator)
}

extension GRDBSchema {

    public static func migrate(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1") { db in
            try createTables(in: db)
        }
    }

    /// Creates every table and join table of the schema in a connection: the first migration,
    /// also usable on its own for an in-memory store.
    public static func createTables(in db: GRDB.Database) throws {
        let registry = EntityRegistry.registry(for: Self.self)
        for table in registry.tables {
            try db.create(table: table.name) { definition in
                for column in table.columns {
                    let created: ColumnDefinition_GRDB
                    if column.name == table.idKey {
                        created = definition.primaryKey(column.name, column.affinity.columnType)
                    } else {
                        created = definition.column(column.name, column.affinity.columnType)
                        if !column.isOptional {
                            created.notNull()
                        }
                    }
                    if let references = column.references {
                        created.indexed().references(references, column: registry.idKey(ofTable: references), onDelete: .setNull, deferred: true)
                    }
                }
                if let typeColumn = table.typeColumn {
                    definition.column(typeColumn, .text).notNull().indexed()
                }
            }
        }
        for join in registry.joinTables {
            try db.create(table: join.name) { definition in
                definition.column(join.ownerKey, .text).notNull().indexed().references(join.ownerTable, column: registry.idKey(ofTable: join.ownerTable), onDelete: .cascade, deferred: true)
                definition.column(join.targetKey, .text).notNull().indexed().references(join.targetTable, column: registry.idKey(ofTable: join.targetTable), onDelete: .cascade, deferred: true)
                definition.primaryKey([join.ownerKey, join.targetKey])
            }
        }
    }
}

/// GRDB's column definition, under a name that doesn't clash with ours.
typealias ColumnDefinition_GRDB = GRDB.ColumnDefinition

extension ColumnDefinition.Affinity {
    /// GRDB's column type.
    var columnType: GRDB.Database.ColumnType {
        switch self {
            case .text: .text
            case .integer: .integer
            case .real, .date: .real
            case .blob: .blob
            case .boolean: .boolean
            case .any: .any
        }
    }
}

//-------------------
// MARK: Registry
//-------------------

/// What a schema's entities declare, read once: the tables with their columns, the hierarchies
/// with their type values, the join tables.
public final class EntityRegistry: Sendable {

    /// A table of the schema, the columns of every entity stored in it merged.
    public struct Table: Sendable {
        /// The table name.
        public let name: String
        /// The identifier column.
        public let idKey: String
        /// The column telling the sub-entities apart, `nil` for a table of one entity.
        public let typeColumn: String?
        /// The columns, the identifier included, in declaration order from the root.
        public let columns: [ColumnDefinition]
        /// The root entity of the table.
        public let root: DatabaseEntity.Type
    }

    /// The tables, in the entities' order.
    public let tables: [Table]

    /// The join tables of the many-to-many relationships.
    public let joinTables: [JoinTableDefinition]

    private let typesByTable: [String: [String: DatabaseEntity.Type]]
    private let descendants: [ObjectIdentifier: [String]]
    private let idKeys: [String: String]
    private let entities: [DatabaseEntity.Type]

    nonisolated(unsafe) private static var registries: [ObjectIdentifier: EntityRegistry] = [:]
    private static let lock = NSLock()

    /// The registry of a schema, built on the first request.
    public static func registry(for schema: any GRDBSchema.Type) -> EntityRegistry {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(schema)
        if let registry = registries[key] {
            return registry
        }
        let registry = EntityRegistry(entities: schema.entities)
        registries[key] = registry
        return registry
    }

    init(entities: [DatabaseEntity.Type]) {
        var tables: [Table] = []
        var tableIndexes: [String: Int] = [:]
        var typesByTable: [String: [String: DatabaseEntity.Type]] = [:]
        var descendants: [ObjectIdentifier: [String]] = [:]
        var joinTables: [JoinTableDefinition] = []
        var seenJoins = Set<String>()
        for entity in entities {
            let table = entity.tableName
            if let index = tableIndexes[table] {
                let existing = tables[index]
                let known = Set(existing.columns.map(\.name))
                // A sub-entity's columns accept NULL: the rows of its siblings don't hold them
                let own = entity.ownColumnDefinitions.filter { !known.contains($0.name) }.map {
                    ColumnDefinition(name: $0.name, affinity: $0.affinity, isOptional: true, references: $0.references)
                }
                tables[index] = Table(
                    name: table,
                    idKey: existing.idKey,
                    typeColumn: existing.typeColumn,
                    columns: existing.columns + own,
                    root: existing.root
                )
            } else {
                tableIndexes[table] = tables.count
                // The root of the hierarchy: the entity without a parent
                var root: DatabaseEntity.Type = entity
                while let parent = root.parentEntityType {
                    root = parent
                }
                tables.append(Table(name: table, idKey: entity.idKey, typeColumn: entity.typeColumn, columns: entity.ownColumnDefinitions, root: root))
            }
            typesByTable[table, default: [:]][entity.typeValue] = entity
            // The type values of an entity and its descendants: an ancestor's fetch takes them all
            var ancestor: (DatabaseEntity.Type)? = entity
            while let current = ancestor {
                descendants[ObjectIdentifier(current), default: []].append(entity.typeValue)
                ancestor = current.parentEntityType
            }
            for join in entity.joinTableDefinitions where seenJoins.insert(join.name).inserted {
                joinTables.append(join)
            }
        }
        self.entities = entities
        self.tables = tables
        self.typesByTable = typesByTable
        self.descendants = descendants
        self.joinTables = joinTables
        self.idKeys = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0.idKey) })
    }

    /// The entity type of a row of a table, by its type value; the root when the table has one
    /// entity.
    public func entityType(table: String, typeValue: String?) -> (DatabaseEntity.Type)? {
        guard let types = typesByTable[table] else { return nil }
        if let typeValue, let type = types[typeValue] {
            return type
        }
        return types.count == 1 ? types.values.first : nil
    }

    /// The type values an entity's fetch matches: its own and its descendants'.
    public func typeValues(of entity: DatabaseEntity.Type) -> [String] {
        descendants[ObjectIdentifier(entity)] ?? [entity.typeValue]
    }

    /// Whether a table holds several entities (a hierarchy).
    public func isHierarchy(table: String) -> Bool {
        (typesByTable[table]?.count ?? 0) > 1
    }

    /// The identifier column of a table.
    public func idKey(ofTable table: String) -> String {
        idKeys[table] ?? "id"
    }

    /// The rank of a table in the insertion order.
    public func rank(ofTable table: String) -> Int {
        tables.firstIndex { $0.name == table } ?? Int.max
    }

    /// Checks the relationships declared by inverse (`inverseKey:`): each key must be a column
    /// of the targets' table (their to-one) or a many-to-many relationship of the targets (its
    /// join table). Run by `Database.setup()`, so that a typo fails the first test.
    ///
    /// - Throws: `DatabaseError.unknownInverseKey` for the first key that resolves to nothing.
    public func validateRelations() throws {
        let columnsByTable = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, Set($0.columns.map(\.name))) })
        for entity in entities {
            for (_, relation) in entity.toManyRelations {
                guard let key = relation.inverseKey else {
                    continue
                }
                let isColumn = columnsByTable[relation.targetTableName]?.contains(key) ?? false
                let isJoin = relation.targetToManyRelations[key]?.joinTableDefinition != nil
                guard isColumn || isJoin else {
                    throw DatabaseError.unknownInverseKey(entity: String(describing: entity), relationship: relation.name, key: key)
                }
            }
        }
    }
}

/// A join table of a many-to-many relationship, as the schema creates it.
public struct JoinTableDefinition: Hashable, Sendable {
    /// The table name.
    public let name: String
    /// The owners' table.
    public let ownerTable: String
    /// The column holding the owner's identifier.
    public let ownerKey: String
    /// The targets' table.
    public let targetTable: String
    /// The column holding the target's identifier.
    public let targetKey: String

    /// Creates a join table definition.
    public init(name: String, ownerTable: String, ownerKey: String, targetTable: String, targetKey: String) {
        self.name = name
        self.ownerTable = ownerTable
        self.ownerKey = ownerKey
        self.targetTable = targetTable
        self.targetKey = targetKey
    }
}
