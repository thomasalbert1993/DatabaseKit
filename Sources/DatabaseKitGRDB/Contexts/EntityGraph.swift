import Foundation
import GRDB

/// The entities loaded in a context, one object per row (Core Data's context): resolves the rows
/// read on the connection to their objects, tracks the inserted, changed and deleted ones, writes
/// them when the context saves, and is discarded with the context's work.
///
/// The pending changes are written on the connection before any query (Core Data's pending changes
/// included in a fetch): what a relationship or a request reads is the graph's state. The
/// transaction still commits only once the work returned, and rolls back when it throws.
///
/// Not `Sendable`, not meant to leave the connection's access: `invalidate()` cuts it from the
/// connection when the work returns, after which any access through an entity traps. The generated
/// code of `@Entity` calls its public members; the rest is the runtime's.
public final class EntityGraph {

    /// Creates the graph on a connection.
    ///
    /// - Parameter db: The connection, valid for the work only.
    /// - Parameter registry: The schema's entities.
    /// - Parameter readOnly: Whether the work is a read: a change is a programmer error.
    /// - Parameter logger: Where the failures the getters can't throw are logged.
    init(
        db: GRDB.Database,
        registry: EntityRegistry,
        readOnly: Bool,
        logger: (any DatabaseLogging)?
    ) {
        self.connection = db
        self.registry = registry
        self.isReadOnly = readOnly
        self.logger = logger
    }

    /// Whether the work is a read: nothing is ever saved, a change traps.
    public let isReadOnly: Bool

    /// The `Database` whose work created the graph, `nil` for a bare connection: what an entity's
    /// `databaseContext` hands back, so a host can find what it attached to the database.
    public internal(set) weak var database: AnyObject?

    /// The schema's entities.
    public let registry: EntityRegistry

    /// Whether the work returned: the graph's objects are zombies.
    public var isInvalidated: Bool {
        connection == nil
    }

    /// The connection, the pending changes written to it first. Traps once the work returned.
    public var db: GRDB.Database {
        get throws {
            try saveChanges()
            return liveConnection
        }
    }


    //-------------------
    // MARK: Lookups
    //-------------------

    /// The entity of a type for an identifier: the loaded one, else its row read and wrapped.
    ///
    /// - Returns: The entity, `nil` when the row doesn't exist, isn't of the type (another
    ///   sub-entity's) or the entity was deleted in this work.
    public func object<E: DatabaseEntity & IdentifiableDatabaseObject>(
        _ type: E.Type,
        id: E.ID
    ) throws -> E? {
        try object(table: E.tableName, id: DatabaseValue.storage(id)) as? E
    }

    /// The entity of a table holding an identifier, whatever its class in the table's hierarchy:
    /// the identity map's, or the row's. `nil` when the row doesn't exist or the entity was
    /// deleted in this work.
    public func object(table: String, id: DatabaseValue) throws -> DatabaseEntity? {
        let key = ObjectKey(table: table, id: id)
        if let known = objects[key] {
            return known.isDeleted ? nil : known
        }
        let db = try self.db
        let idKey = registry.idKey(ofTable: table)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) = ?", arguments: [id]) else {
            return nil
        }
        return try register(row: row, table: table)
    }

    /// The entities of a type the rows of a query describe, each resolved through the identity
    /// map: a loaded object is returned as it is, the deleted left out, a row of another type
    /// (another sub-entity's) left out too. The pending changes are written first.
    public func objects<E: DatabaseEntity & IdentifiableDatabaseObject>(
        _ type: E.Type,
        sql: String,
        arguments: StatementArguments = StatementArguments()
    ) throws -> [E] {
        let rows = try Row.fetchAll(try db, sql: sql, arguments: arguments)
        return try rows.compactMap { try object(E.self, row: $0) }
    }

    /// The entity of a type a row describes, resolved through the identity map.
    public func object<E: DatabaseEntity & IdentifiableDatabaseObject>(
        _ type: E.Type,
        row: Row
    ) throws -> E? {
        let idKey = registry.idKey(ofTable: E.tableName)
        let identity: DatabaseValue = row[idKey]
        if let known = objects[ObjectKey(table: E.tableName, id: identity)] {
            return known.isDeleted ? nil : known as? E
        }
        return try register(row: row, table: E.tableName) as? E
    }

    /// Resolves an entity for a getter, which can't throw: a failure is kept and thrown when the
    /// work returns.
    public func toOne<E: DatabaseEntity & IdentifiableDatabaseObject>(
        _ type: E.Type,
        id: E.ID?
    ) -> E? {
        guard let id else {
            return nil
        }
        do {
            return try object(type, id: id)
        } catch {
            record(error)
            return nil
        }
    }

    /// The targets of a to-many relationship of an owner, their identifiers read once per work,
    /// the rows not loaded yet read in one query (not one per target). A failure is kept and
    /// thrown when the work returns.
    public func toMany<Owner: DatabaseEntity & IdentifiableDatabaseObject, Target: DatabaseEntity & IdentifiableDatabaseObject>(
        _ relation: ToManyRelation<Owner, Target>,
        of owner: Owner
    ) -> [Target] {
        let key = RelationKey(table: Owner.tableName, id: owner.databaseIdentity, relation: relation.name, targetTable: Target.tableName)
        if relatedIDs[key] == nil {
            do {
                relatedIDs[key] = try relation.targetIDs(ownerID: owner.databaseIdentity, registry: registry, in: try db)
            } catch {
                record(error)
                return []
            }
        }
        let ids = relatedIDs[key] ?? []
        loadMissing(Target.self, ids: ids)
        return ids.compactMap { id in
            guard let known = objects[ObjectKey(table: Target.tableName, id: id)], !known.isDeleted else {
                return nil
            }
            return known as? Target
        }
    }

    /// Writes the targets of a many-to-many relationship (its join table replaced); a relationship
    /// by foreign key is written through the targets' to-one.
    public func setToMany<Owner: DatabaseEntity & IdentifiableDatabaseObject, Target: DatabaseEntity & IdentifiableDatabaseObject>(
        _ relation: ToManyRelation<Owner, Target>,
        of owner: Owner,
        targets: [Target]
    ) throws {
        precondition(!isReadOnly, "A read context can't write \(Owner.self).\(relation.name)")
        let join: JoinTableDefinition
        switch relation.resolvedKind {
            case .foreignKey(let column):
                // The targets' column: the ones left out unlinked, the new ones linked
                let current = toMany(relation, of: owner)
                let wanted = Set(targets.map(\.databaseIdentity))
                for target in current where !wanted.contains(target.databaseIdentity) {
                    target.setStorageValue(nil, forKey: column)
                }
                for target in targets {
                    target.setStorageValue(owner.id, forKey: column)
                }
                forgetRelations(ofTable: Owner.tableName)
                return
            case .join(let definition):
                join = definition
            case .inverse:
                preconditionFailure("An inverse resolves to a foreign key or a join")
        }
        let db = try self.db
        let ownerID = owner.databaseIdentity
        let stored = try DatabaseValue.fetchSet(db, sql: "SELECT \(join.targetKey.quotedDatabaseIdentifier) FROM \(join.name.quotedDatabaseIdentifier) WHERE \(join.ownerKey.quotedDatabaseIdentifier) = ?", arguments: [ownerID])
        let wanted = targets.map(\.databaseIdentity)
        guard stored != Set(wanted) else {
            return // the same targets: not a change
        }
        try db.execute(sql: "DELETE FROM \(join.name.quotedDatabaseIdentifier) WHERE \(join.ownerKey.quotedDatabaseIdentifier) = ?", arguments: [ownerID])
        for target in wanted {
            try db.execute(sql: "INSERT OR IGNORE INTO \(join.name.quotedDatabaseIdentifier) (\(join.ownerKey.quotedDatabaseIdentifier), \(join.targetKey.quotedDatabaseIdentifier)) VALUES (?, ?)", arguments: [ownerID, target])
        }
        didWrite = true
        forgetRelations(ofTable: Owner.tableName)
        forgetRelations(ofTable: Target.tableName)
    }


    //-------------------
    // MARK: Changes
    //-------------------

    /// A new object of a type with an identifier, every other column at its default, inserted
    /// when the work returns (or before the next query).
    public func insert<E: DatabaseEntity & IdentifiableDatabaseObject>(
        _ type: E.Type,
        id: E.ID
    ) -> E {
        // The metatype given, not `E`: called through a metatype value (`let type: Asset.Type =
        // Lens.self`), the object is of the dynamic type, its row of that type's value.
        precondition(!isReadOnly, "A read context can't insert \(type) '\(id)'")
        let key = ObjectKey(table: type.tableName, id: DatabaseValue.storage(id))
        precondition(objects[key] == nil, "\(type) '\(id)' is already loaded")
        let entity = type.init(graph: self)
        entity.setStorageValue(id, forKey: type.idKey)
        if let typeColumn = type.typeColumn {
            entity.setStorageValue(type.typeValue, forKey: typeColumn)
        }
        entity.identityKey = DatabaseValue.storage(id)
        entity.isDirty = false
        objects[key] = entity
        pending.append(entity)
        forgetRelations(ofTable: type.tableName)
        return entity
    }

    /// Marks an entity deleted, what goes with it too (`cascadeDeletion()`); the row goes when the
    /// work returns (or before the next query).
    public func delete(_ entity: DatabaseEntity) {
        precondition(!isReadOnly, "A read context can't delete \(type(of: entity))")
        guard !entity.isDeleted else {
            return
        }
        entity.cascadeDeletion()
        entity.isDeleted = true
        noteChange(of: entity)
        if let type = type(of: entity) as? DatabaseEntity.Type {
            forgetRelations(ofTable: type.tableName)
            nullifyLoadedReferences(to: entity, table: type.tableName)
        }
    }

    /// Clears the to-one columns of the loaded objects naming a deleted entity, as the database's
    /// `ON DELETE SET NULL` does for the rows: an object saved later in the work would write the
    /// identifier back, and fail the foreign key (Core Data's nullify rule does the same).
    private func nullifyLoadedReferences(
        to deleted: DatabaseEntity,
        table deletedTable: String
    ) {
        var columnsByTable = [String: [String]]()
        for table in registry.tables {
            let columns = table.columns.filter { $0.references == deletedTable }.map(\.name)
            if !columns.isEmpty {
                columnsByTable[table.name] = columns
            }
        }
        guard !columnsByTable.isEmpty else {
            return
        }
        let deletedID = deleted.identityKey
        for (key, object) in objects where !object.isDeleted && object !== deleted {
            guard let columns = columnsByTable[key.table] else {
                continue
            }
            var values = [String: DatabaseValue]()
            guard (try? object.encodeStorage(into: &values)) != nil else {
                continue
            }
            for column in columns where values[column] == deletedID {
                object.setStorageValue(nil, forKey: column)
                noteChange(of: object)
            }
        }
    }

    /// Deletes the rows of a table a condition matches: the loaded ones through the graph (what
    /// goes with them too), the others by one `DELETE` now.
    public func deleteAll(
        table: String,
        where condition: SQLFragment
    ) throws {
        precondition(!isReadOnly, "A read context can't delete from \(table)")
        let db = try self.db
        let idKey = registry.idKey(ofTable: table)
        let ids = try DatabaseValue.fetchAll(db, sql: "SELECT \(idKey.quotedDatabaseIdentifier) FROM \(table.quotedDatabaseIdentifier) WHERE \(condition.sql)", arguments: condition.arguments)
        var unloaded = [DatabaseValue]()
        for id in ids {
            if let known = objects[ObjectKey(table: table, id: id)] {
                delete(known)
            } else {
                unloaded.append(id)
            }
        }
        for chunk in unloaded.chunked(by: Self.queryChunkSize) {
            didWrite = true
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) IN (\(placeholders))", arguments: StatementArguments(chunk))
        }
        forgetRelations(ofTable: table)
    }

    /// Forgets an entity inserted in this work, nothing written (its creation failed).
    public func discardInserted(_ entity: DatabaseEntity) {
        precondition(entity.isInserted, "\(type(of: entity)) is stored: delete it instead")
        pending.removeAll { $0 === entity }
        if let key = key(of: entity) {
            objects[key] = nil
        }
        entity.isDeleted = true
    }

    /// Records that an entity changed, once until saved; the relationships leading to its table
    /// are read again (a foreign key may have moved).
    public func noteChange(of entity: DatabaseEntity) {
        precondition(!isReadOnly, "A read context can't change \(type(of: entity))")
        if !pending.contains(where: { $0 === entity }) {
            pending.append(entity)
        }
        if let type = type(of: entity) as? DatabaseEntity.Type {
            forgetRelations(ofTable: type.tableName)
        }
    }

    /// Whether the work changed anything since its last save: an entity inserted or deleted, a
    /// column whose value changed, a join written with other targets — written already by a query's
    /// flush or not. A value assigned again isn't a change; after `didSave()`, nothing is (as Core
    /// Data's `hasChanges` after a save).
    public var hasChanges: Bool {
        didWrite || pending.contains { $0.isInserted || $0.isDeleted || $0.hasStorageChanges }
    }

    /// Records an explicit save of the context: the changes written are no longer changes.
    func didSave() {
        didWrite = false
    }

    /// Writes the pending changes on the connection: the inserts, then the updates, then the
    /// deletes, each in the tables' order (the deletes reversed). Rethrows the failure of a lazy
    /// load met by a getter (which can't throw), so that a work that read a broken relationship
    /// doesn't save.
    public func saveChanges() throws {
        if let failure {
            throw failure
        }
        guard !pending.isEmpty else {
            return
        }
        let changes = pending.sorted { rank(of: $0) < rank(of: $1) }
        pending.removeAll()
        let db = liveConnection
        for entity in changes where entity.isInserted && !entity.isDeleted {
            try persistInsert(entity, in: db)
            didWrite = true
        }
        for entity in changes where !entity.isInserted && !entity.isDeleted {
            if try persistUpdateIfChanged(entity, in: db) {
                didWrite = true
            }
        }
        for entity in changes.reversed() where entity.isDeleted {
            if !entity.isInserted {
                try persistDelete(entity, in: db)
                didWrite = true
            }
            if let key = key(of: entity) {
                objects[key] = nil
            }
        }
    }

    /// Cuts the graph from its connection (the work returned): the objects are released, a later
    /// access through an entity traps.
    func invalidate() {
        connection = nil
        objects.removeAll()
        relatedIDs.removeAll()
        pending.removeAll()
        sessionObjects.removeAll()
    }

    /// An object kept for the work by a type that needs one per context, made on the first request.
    public func sessionObject<T: AnyObject>(
        _ type: T.Type,
        make: () -> T
    ) -> T {
        if let object = sessionObjects[ObjectIdentifier(type)] as? T {
            return object
        }
        let object = make()
        sessionObjects[ObjectIdentifier(type)] = object
        return object
    }

    /// Keeps the failure of a read a getter couldn't throw, thrown when the work returns (the
    /// first one kept), and logs it.
    public func recordFailure(_ error: any Error) {
        if failure == nil {
            failure = error
            logger?.error("A read failed in a getter", error)
        }
    }


    //---------------
    // MARK: Private
    //---------------

    private struct ObjectKey: Hashable {
        let table: String
        let id: DatabaseValue
    }

    private struct RelationKey: Hashable {
        let table: String
        let id: DatabaseValue
        let relation: String
        let targetTable: String
    }

    private var connection: GRDB.Database?
    private let logger: (any DatabaseLogging)?
    /// The identity map: one object per row, keyed by table (a hierarchy shares one) and identifier.
    private var objects: [ObjectKey: DatabaseEntity] = [:]
    /// The to-many relationships read, by owner.
    private var relatedIDs: [RelationKey: [DatabaseValue]] = [:]
    /// The entities to write, in the order they changed.
    private var pending: [DatabaseEntity] = []
    private var didWrite = false
    /// The first failure of a lazy load.
    private var failure: (any Error)?
    /// The objects kept for the work, by type (see `sessionObject(_:make:)`).
    private var sessionObjects: [ObjectIdentifier: AnyObject] = [:]
    /// The identifiers a query binds at most (SQLite's limit on the variables is far higher, the
    /// statements stay short).
    private static let queryChunkSize = 500

    private var liveConnection: GRDB.Database {
        guard let connection else {
            preconditionFailure("The context's work returned: its entities can't be used anymore")
        }
        return connection
    }

    /// Wraps a row in the entity of its type (the hierarchy's type column read) and registers it.
    private func register(
        row: Row,
        table: String
    ) throws -> DatabaseEntity {
        let idKey = registry.idKey(ofTable: table)
        let identity: DatabaseValue = row[idKey]
        var typeValue: String?
        if let typeColumn = registry.tables.first(where: { $0.name == table })?.typeColumn {
            typeValue = row[typeColumn]
        }
        guard let type = registry.entityType(table: table, typeValue: typeValue) else {
            throw DatabaseError.unknownEntityType(table: table, typeValue: typeValue ?? "")
        }
        let entity = try type.init(row: row, graph: self)
        entity.identityKey = identity
        objects[ObjectKey(table: table, id: identity)] = entity
        return entity
    }

    /// Loads the rows of some identifiers that aren't in the identity map, by chunks: one query
    /// for the lot instead of one per row. A failure is kept for the work's return.
    private func loadMissing<E: DatabaseEntity & IdentifiableDatabaseObject>(
        _ type: E.Type,
        ids: [DatabaseValue]
    ) {
        let missing = ids.filter { objects[ObjectKey(table: E.tableName, id: $0)] == nil }
        guard !missing.isEmpty else {
            return
        }
        let idKey = registry.idKey(ofTable: E.tableName)
        do {
            for chunk in missing.chunked(by: Self.queryChunkSize) {
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let rows = try Row.fetchAll(liveConnection, sql: "SELECT * FROM \(E.tableName.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) IN (\(placeholders))", arguments: StatementArguments(chunk))
                for row in rows {
                    _ = try register(row: row, table: E.tableName)
                }
            }
        } catch {
            record(error)
        }
    }

    private func forgetRelations(ofTable table: String) {
        relatedIDs = relatedIDs.filter { $0.key.targetTable != table && $0.key.table != table }
    }

    private func key(of entity: DatabaseEntity) -> ObjectKey? {
        guard let type = type(of: entity) as? DatabaseEntity.Type else {
            return nil
        }
        return ObjectKey(table: type.tableName, id: entity.identityKey)
    }

    private func rank(of entity: DatabaseEntity) -> Int {
        guard let type = type(of: entity) as? DatabaseEntity.Type else {
            return Int.max
        }
        return registry.rank(ofTable: type.tableName)
    }

    private func record(_ error: any Error) {
        recordFailure(error)
    }

    private func persistInsert(_ entity: DatabaseEntity, in db: GRDB.Database) throws {
        guard let type = type(of: entity) as? DatabaseEntity.Type else {
            return
        }
        var values: [String: DatabaseValue] = [:]
        try entity.encodeStorage(into: &values)
        let columns = values.keys.sorted()
        let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
        // Aborts on an existing identifier: a placeholder never overwrites a row
        try db.execute(
            sql: "INSERT INTO \(type.tableName.quotedDatabaseIdentifier) (\(columns.map { $0.quotedDatabaseIdentifier }.joined(separator: ", "))) VALUES (\(placeholders))",
            arguments: StatementArguments(columns.map { values[$0] ?? .null })
        )
        entity.didSaveStorage()
        entity.isInserted = false
        entity.isDirty = false
    }

    private func persistUpdateIfChanged(_ entity: DatabaseEntity, in db: GRDB.Database) throws -> Bool {
        guard entity.hasStorageChanges, let type = type(of: entity) as? DatabaseEntity.Type else {
            return false
        }
        var values: [String: DatabaseValue] = [:]
        try entity.encodeStorage(into: &values)
        let idKey = registry.idKey(ofTable: type.tableName)
        let assignments = values.keys.sorted().filter { $0 != idKey }
        guard !assignments.isEmpty else {
            return false
        }
        try db.execute(
            sql: "UPDATE \(type.tableName.quotedDatabaseIdentifier) SET \(assignments.map { "\($0.quotedDatabaseIdentifier) = ?" }.joined(separator: ", ")) WHERE \(idKey.quotedDatabaseIdentifier) = ?",
            arguments: StatementArguments(assignments.map { values[$0] ?? .null }) + [entity.identityKey]
        )
        entity.didSaveStorage()
        entity.isDirty = false
        return true
    }

    private func persistDelete(_ entity: DatabaseEntity, in db: GRDB.Database) throws {
        guard let type = type(of: entity) as? DatabaseEntity.Type else {
            return
        }
        let idKey = registry.idKey(ofTable: type.tableName)
        try db.execute(sql: "DELETE FROM \(type.tableName.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) = ?", arguments: [entity.identityKey])
    }
}

extension Array {
    /// The array by slices of a size at most.
    func chunked(by size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0 ..< Swift.min($0 + size, count)] }
    }
}
