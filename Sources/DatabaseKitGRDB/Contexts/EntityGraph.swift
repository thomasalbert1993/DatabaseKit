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
/// A work's graph holds the work's connection: not `Sendable`, not meant to leave the connection's
/// access, `invalidate()` cuts it from the connection when the work returns, after which any
/// access through an entity traps. The view context's graph is *detached*: it holds no connection,
/// reads in a short read of the database each time it needs one, writes in a transaction of its
/// own, and lives as long as the store (see `Database.viewContext`). The generated code of
/// `@Entity` calls its public members; the rest is the runtime's.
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
        self.access = .connection(db)
        self.registry = registry
        self.isReadOnly = readOnly
        self.logger = logger
    }

    /// Creates a detached graph, the view context's: no connection held, each read opened on the
    /// store when needed.
    ///
    /// - Parameter store: How the graph reaches the store.
    /// - Parameter registry: The schema's entities.
    /// - Parameter logger: Where the failures the getters can't throw are logged.
    init(
        detached store: DetachedStore,
        registry: EntityRegistry,
        logger: (any DatabaseLogging)?
    ) {
        self.access = .detached(store)
        self.registry = registry
        self.isReadOnly = false
        self.logger = logger
    }

    /// How a detached graph reaches its store.
    struct DetachedStore {
        /// The store's writer, read and written through; throws when the store isn't open.
        let writer: () throws -> any DatabaseWriter
        /// Whether the store the graph was made for is still the open one (no `clear()` since).
        let isCurrent: () -> Bool
    }

    /// Whether the work is a read: nothing is ever saved, a change traps.
    public let isReadOnly: Bool

    /// The `Database` whose work created the graph, `nil` for a bare connection: what an entity's
    /// `databaseContext` hands back, so a host can find what it attached to the database.
    public internal(set) weak var database: AnyObject?

    /// The schema's entities.
    public let registry: EntityRegistry

    /// Whether the graph is detached (the view context's): it holds no connection.
    public var isDetached: Bool {
        if case .detached = access {
            return true
        }
        return false
    }

    /// Whether the work returned, or (the view context's graph) the store was cleared since: the
    /// graph's objects are zombies.
    public var isInvalidated: Bool {
        switch access {
            case .connection:
                return false
            case .detached(let store):
                return !store.isCurrent()
            case .invalidated:
                return true
        }
    }

    /// The connection, the pending changes written to it first. Traps once the work returned.
    ///
    /// - Throws: `DatabaseError.connectionUnavailable` for a detached graph (the view context's),
    ///   which holds no connection to hand out: `withConnection(_:)` runs on one.
    public var db: GRDB.Database {
        get throws {
            switch access {
                case .connection(let db):
                    try saveChanges()
                    return db
                case .detached(let store):
                    checkCurrent(store)
                    throw DatabaseError.connectionUnavailable
                case .invalidated:
                    trapInvalidated()
            }
        }
    }

    /// Runs a body on a connection, the pending changes written first: the work's connection, or,
    /// for a detached graph, a read of the store — in the write transaction of its pending changes
    /// when it has some, so that the body reads them.
    ///
    /// - Throws: The failure of the pending changes' write, or whatever the body throws.
    public func withConnection<T>(_ body: (GRDB.Database) throws -> T) throws -> T {
        try withConnection(flushing: true, body)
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
        let idKey = registry.idKey(ofTable: table)
        let row = try withConnection { db in
            try Row.fetchOne(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) = ?", arguments: [id])
        }
        guard let row else {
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
        let rows = try withConnection { db in
            try Row.fetchAll(db, sql: sql, arguments: arguments)
        }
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
                let ownerID = owner.databaseIdentity
                relatedIDs[key] = try withConnection { db in
                    try relation.targetIDs(ownerID: ownerID, registry: registry, in: db)
                }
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
        let ownerID = owner.databaseIdentity
        let stored = try withConnection { db in
            try DatabaseValue.fetchSet(db, sql: "SELECT \(join.targetKey.quotedDatabaseIdentifier) FROM \(join.name.quotedDatabaseIdentifier) WHERE \(join.ownerKey.quotedDatabaseIdentifier) = ?", arguments: [ownerID])
        }
        let wanted = targets.map(\.databaseIdentity)
        guard stored != Set(wanted) else {
            return // the same targets: not a change
        }
        // The view context writes the join at once, in a transaction of its own
        try withWriteConnection { db in
            try db.execute(sql: "DELETE FROM \(join.name.quotedDatabaseIdentifier) WHERE \(join.ownerKey.quotedDatabaseIdentifier) = ?", arguments: [ownerID])
            for target in wanted {
                try db.execute(sql: "INSERT OR IGNORE INTO \(join.name.quotedDatabaseIdentifier) (\(join.ownerKey.quotedDatabaseIdentifier), \(join.targetKey.quotedDatabaseIdentifier)) VALUES (?, ?)", arguments: [ownerID, target])
            }
            didWrite = true
        }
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
    /// goes with them too), the others by one `DELETE` now — in the view context, in a
    /// transaction of its own, its pending changes written with it.
    public func deleteAll(
        table: String,
        where condition: SQLFragment
    ) throws {
        precondition(!isReadOnly, "A read context can't delete from \(table)")
        let idKey = registry.idKey(ofTable: table)
        let ids = try withConnection { db in
            try DatabaseValue.fetchAll(db, sql: "SELECT \(idKey.quotedDatabaseIdentifier) FROM \(table.quotedDatabaseIdentifier) WHERE \(condition.sql)", arguments: condition.arguments)
        }
        var unloaded = [DatabaseValue]()
        for id in ids {
            if let known = objects[ObjectKey(table: table, id: id)] {
                delete(known)
            } else {
                unloaded.append(id)
            }
        }
        if !unloaded.isEmpty {
            try withWriteConnection { db in
                for chunk in unloaded.chunked(by: Self.queryChunkSize) {
                    didWrite = true
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) IN (\(placeholders))", arguments: StatementArguments(chunk))
                }
            }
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

    /// Called before the graph's changes are saved, with them (see `Database.observeWillSave(_:)`):
    /// a work's at its explicit saves and when it returns, the view context's before each of its
    /// write transactions — which commit its changes. What it changes is written with the rest.
    var willSave: ((EntityGraph, ContextChanges) -> Void)?

    /// Saves the pending changes, `willSave` told first: a work's are written on its connection,
    /// committed when it returns; the view context's are committed at once.
    func save() throws {
        guard !isDetached else {
            try saveChanges() // its write transaction tells `willSave`
            return
        }
        reportWillSave()
        try saveChanges()
        unreportedWrites.removeAll() // what `willSave` changed is saved, not reported again
    }

    /// Writes the pending changes on the connection: the inserts, then the updates, then the
    /// deletes, each in the tables' order (the deletes reversed). Rethrows the failure of a lazy
    /// load met by a getter (which can't throw), so that a work that read a broken relationship
    /// doesn't save.
    ///
    /// A detached graph (the view context's) writes them in a write transaction of its own,
    /// committed before this returns: they are saved. When the transaction fails, nothing of it
    /// is kept and the changes stay pending; a getter's failure is thrown once, then forgotten.
    public func saveChanges() throws {
        if let failure {
            if isDetached {
                self.failure = nil
            }
            throw failure
        }
        guard !pending.isEmpty else {
            return
        }
        switch access {
            case .connection(let db):
                commit(try writePending(on: db))
            case .detached(let store):
                checkCurrent(store)
                if let held = heldConnection {
                    uncommitted.append(try writePending(on: held))
                } else {
                    try writeTransaction(store) { _ in }
                }
            case .invalidated:
                trapInvalidated()
        }
    }

    /// Cuts the graph from its connection (the work returned, or the view context was replaced):
    /// the objects are released, a later access through an entity traps.
    func invalidate() {
        access = .invalidated
        objects.removeAll()
        relatedIDs.removeAll()
        pending.removeAll()
        uncommitted.removeAll()
        sessionObjects.removeAll()
    }

    /// The identifiers of the rows the work wrote, by table: what the view context reads again
    /// once the work committed.
    private(set) var writtenRows: [String: Set<DatabaseValue>] = [:]


    //-------------------
    // MARK: Refresh
    //-------------------

    /// Brings a detached graph (the view context's) up to date with a write committed by a work,
    /// as Core Data merges a background save into the view context: the cached to-many
    /// relationships of the tables touched forgotten, every loaded object whose row changed read
    /// again, and the one whose row is gone marked deleted (a zombie). An object with pending
    /// changes keeps them; an inserted one not saved yet is left alone. A failure is logged.
    func merge(_ changes: StoreChanges) {
        guard case .detached(let store) = access, store.isCurrent(), !changes.isEmpty else {
            return
        }
        for table in changes.tables {
            forgetRelations(ofTable: table)
        }
        var stale = [String: [DatabaseEntity]]()
        for (key, object) in objects where !object.isInserted && !object.isDeleted {
            if changes.unknownTables.contains(key.table) || changes.rows[key.table]?.contains(key.id) == true {
                stale[key.table, default: []].append(object)
            }
        }
        guard !stale.isEmpty else {
            return
        }
        do {
            let rows = try store.writer().read { db in
                var rows = [String: [DatabaseValue: Row]]()
                for (table, entities) in stale {
                    let idKey = registry.idKey(ofTable: table)
                    for chunk in entities.map(\.identityKey).chunked(by: Self.queryChunkSize) {
                        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                        let fetched = try Row.fetchAll(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) IN (\(placeholders))", arguments: StatementArguments(chunk))
                        for row in fetched {
                            rows[table, default: [:]][row[idKey]] = row
                        }
                    }
                }
                return rows
            }
            for (table, entities) in stale {
                for entity in entities {
                    let hasPendingChanges = pending.contains { $0 === entity }
                    if let row = rows[table]?[entity.identityKey] {
                        guard !hasPendingChanges else {
                            continue // the context's own changes trump the store's
                        }
                        try entity.reloadStorage(from: row)
                        entity.isDirty = false
                        pending.removeAll { $0 === entity }
                    } else {
                        // The row is gone: the object is deleted, as Core Data's after a merge
                        pending.removeAll { $0 === entity }
                        entity.isDeleted = true
                        objects[ObjectKey(table: table, id: entity.identityKey)] = nil
                    }
                }
                forgetRelations(ofTable: table)
            }
        } catch {
            logger?.error("Failed to refresh the view context", error)
        }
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

    private enum Access {
        /// A work's: its connection, valid for the work only.
        case connection(GRDB.Database)
        /// The view context's: no connection held.
        case detached(DetachedStore)
        /// The work returned, or the view context was replaced.
        case invalidated
    }

    /// The changes a write took from `pending`, executed but not committed yet.
    private struct WrittenChanges {
        /// The entities taken from `pending`, put back when the transaction fails (detached).
        var taken: [DatabaseEntity] = []
        /// The entities whose row was inserted or updated.
        var saved: [DatabaseEntity] = []
        /// The entities whose row was deleted, or that were inserted and deleted before a write.
        var deleted: [DatabaseEntity] = []
        /// Whether a statement ran.
        var didWrite = false
    }

    private var access: Access
    /// The connection of the detached graph's write transaction while it runs: what its reads use
    /// meanwhile (a read of the store from inside the write would not be reentrant).
    private var heldConnection: GRDB.Database?
    /// The writes of the detached graph's transaction, applied to the objects once it commits.
    private var uncommitted: [WrittenChanges] = []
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

    /// Runs a body on a connection: the work's, the detached graph's write transaction while it
    /// runs, or a read of the store. With `flushing`, the pending changes are written first — for
    /// a detached graph, in a write transaction the body then reads in.
    private func withConnection<T>(
        flushing: Bool,
        _ body: (GRDB.Database) throws -> T
    ) throws -> T {
        switch access {
            case .connection(let db):
                if flushing {
                    try saveChanges()
                }
                return try body(db)
            case .detached(let store):
                checkCurrent(store)
                if let held = heldConnection {
                    if flushing {
                        try saveChanges()
                    }
                    return try body(held)
                }
                if flushing && (!pending.isEmpty || failure != nil) {
                    if let failure {
                        self.failure = nil
                        throw failure
                    }
                    return try writeTransaction(store, body)
                }
                return try store.writer().read(body)
            case .invalidated:
                trapInvalidated()
        }
    }

    /// Runs a body that writes on a connection, the pending changes written first: the work's,
    /// or, for a detached graph, a write transaction of its own, committed before this returns.
    private func withWriteConnection<T>(_ body: (GRDB.Database) throws -> T) throws -> T {
        switch access {
            case .connection, .invalidated:
                return try withConnection(flushing: true, body)
            case .detached(let store):
                checkCurrent(store)
                if heldConnection != nil {
                    return try withConnection(flushing: true, body)
                }
                if let failure {
                    self.failure = nil
                    throw failure
                }
                return try writeTransaction(store, body)
        }
    }

    /// The write transaction of a detached graph: its pending changes written, then the body run
    /// on the same connection. Once committed the written objects are saved and the graph has no
    /// changes; when it fails, the changes it took are pending again.
    private func writeTransaction<T>(
        _ store: DetachedStore,
        _ body: (GRDB.Database) throws -> T
    ) throws -> T {
        precondition(heldConnection == nil, "The view context's write transaction is not reentrant")
        let result: T
        do {
            result = try store.writer().write { db in
                heldConnection = db
                defer { heldConnection = nil }
                reportWillSave() // its changes written with the rest, in the transaction
                uncommitted.append(try writePending(on: db))
                return try body(db)
            }
        } catch {
            pending = uncommitted.flatMap(\.taken) + pending
            uncommitted.removeAll()
            throw error
        }
        for written in uncommitted {
            commit(written)
        }
        uncommitted.removeAll()
        didWrite = false // committed: saved, as `save()` does
        return result
    }

    /// Executes the pending changes' statements on a connection, the objects left as they are:
    /// `commit(_:)` marks them saved once the statements (and, detached, the transaction) succeed.
    private func writePending(on db: GRDB.Database) throws -> WrittenChanges {
        var written = WrittenChanges()
        guard !pending.isEmpty else {
            return written
        }
        // Once each: an object can be noted again before it was written
        var seen = Set<ObjectIdentifier>()
        let changes = pending
            .filter { seen.insert(ObjectIdentifier($0)).inserted }
            .sorted { rank(of: $0) < rank(of: $1) }
        pending.removeAll()
        written.taken = changes
        do {
            // The identifiers changed first (`assignID`): the stored rows and the rows naming them re-keyed, the
            // objects too, so that the rows written next name the new identifiers
            for entity in changes where !entity.isDeleted {
                if try rekeyIfNeeded(entity, writing: !entity.isInserted, in: db, changes: changes) {
                    written.didWrite = true
                }
            }
            for entity in changes where entity.isInserted && !entity.isDeleted {
                try persistInsert(entity, in: db)
                written.saved.append(entity)
                written.didWrite = true
            }
            for entity in changes where !entity.isInserted && !entity.isDeleted {
                if try persistUpdateIfChanged(entity, in: db) {
                    written.saved.append(entity)
                    written.didWrite = true
                }
            }
            for entity in changes.reversed() where entity.isDeleted {
                if !entity.isInserted {
                    try persistDelete(entity, in: db)
                    written.didWrite = true
                }
                written.deleted.append(entity)
            }
        } catch {
            if isDetached {
                pending = changes + pending
            }
            throw error
        }
        return written
    }

    /// Marks the objects of a write saved: the inserted and updated ones as stored, the deleted
    /// ones out of the identity map. A work's graph keeps the rows for the view context's refresh.
    private func commit(_ written: WrittenChanges) {
        let recordsRows = !isDetached
        for entity in written.saved {
            if recordsRows {
                noteUnreportedWrite(of: entity, kind: entity.isInserted ? .inserted : .updated)
            }
            entity.didSaveStorage()
            entity.isInserted = false
            entity.isDirty = false
            if recordsRows, let key = key(of: entity) {
                writtenRows[key.table, default: []].insert(key.id)
            }
        }
        for entity in written.deleted {
            if recordsRows {
                noteUnreportedWrite(of: entity, kind: .deleted)
            }
            guard let key = key(of: entity) else {
                continue
            }
            if recordsRows && !entity.isInserted {
                writtenRows[key.table, default: []].insert(key.id)
            }
            objects[key] = nil
        }
        if written.didWrite {
            didWrite = true
        }
    }

    /// How a change of an object was written.
    private enum WrittenChange {
        case inserted
        case updated
        case deleted
    }

    /// The objects a work's query flushes wrote since `willSave` was last told, in the order they
    /// were first written, with how: told with the pending ones at the next save.
    private var unreportedWrites: [(entity: DatabaseEntity, change: WrittenChange)] = []

    /// Whether `willSave` runs: a save it makes doesn't tell it again.
    private var isReportingWillSave = false

    /// Records a work's write of an object for its next report: an insertion stays one when the
    /// object is updated after, and is forgotten when it is deleted (neither saved nor reported).
    private func noteUnreportedWrite(
        of entity: DatabaseEntity,
        kind: WrittenChange
    ) {
        guard willSave != nil else {
            return
        }
        guard let index = unreportedWrites.firstIndex(where: { $0.entity === entity }) else {
            if !(kind == .deleted && entity.isInserted) { // inserted and deleted before any write
                unreportedWrites.append((entity, kind))
            }
            return
        }
        switch (unreportedWrites[index].change, kind) {
            case (.inserted, .deleted):
                unreportedWrites.remove(at: index)
            case (_, .deleted):
                unreportedWrites[index].change = .deleted
            default:
                break
        }
    }

    /// Tells `willSave` the changes since it was last told: the written ones (`unreportedWrites`)
    /// and the pending ones. Nothing when there are none.
    private func reportWillSave() {
        guard let willSave, !isReportingWillSave else {
            return
        }
        var changes = unreportedWrites
        for entity in pending where !changes.contains(where: { $0.entity === entity }) {
            switch (entity.isInserted, entity.isDeleted) {
                case (true, false):
                    changes.append((entity, .inserted))
                case (false, true):
                    changes.append((entity, .deleted))
                case (false, false) where entity.hasStorageChanges:
                    changes.append((entity, .updated))
                default:
                    break
            }
        }
        for (index, change) in changes.enumerated().reversed() where change.entity.isDeleted && change.change != .deleted {
            if change.change == .inserted {
                changes.remove(at: index) // inserted, then deleted before the save
            } else {
                changes[index].change = .deleted
            }
        }
        unreportedWrites.removeAll()
        guard !changes.isEmpty else {
            return
        }
        func objects(_ kind: WrittenChange) -> [any DatabaseObject] {
            changes.filter { $0.change == kind }.compactMap { $0.entity as? any DatabaseObject }
        }
        isReportingWillSave = true
        defer { isReportingWillSave = false }
        willSave(self, ContextChanges(inserted: objects(.inserted), updated: objects(.updated), deleted: objects(.deleted)))
    }

    private func checkCurrent(_ store: DetachedStore) {
        if !store.isCurrent() {
            preconditionFailure("The store was cleared: the view context's entities can't be used anymore")
        }
    }

    private func trapInvalidated() -> Never {
        preconditionFailure("The context's work returned: its entities can't be used anymore")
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
                let rows = try withConnection(flushing: false) { db in
                    try Row.fetchAll(db, sql: "SELECT * FROM \(E.tableName.quotedDatabaseIdentifier) WHERE \(idKey.quotedDatabaseIdentifier) IN (\(placeholders))", arguments: StatementArguments(chunk))
                }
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
        return true
    }

    /// Re-keys an entity whose identifier changed since it was loaded or inserted (core-swift's `assignID`, a project
    /// given its server's identifier): its row's primary key updated, the columns and join tables naming it updated in
    /// the same statement batch (the foreign keys are deferred and don't cascade the updates), then the identity map
    /// and the loaded objects naming it follow — those not written by this flush marked saved, the database holding
    /// their new value already.
    ///
    /// - Parameter entity: The entity.
    /// - Parameter writing: Whether its row is stored (an inserted one is only re-keyed in the graph).
    /// - Parameter db: The connection.
    /// - Parameter changes: The objects written by this flush.
    ///
    /// - Returns: Whether a statement ran.
    private func rekeyIfNeeded(
        _ entity: DatabaseEntity,
        writing: Bool,
        in db: GRDB.Database,
        changes: [DatabaseEntity]
    ) throws -> Bool {
        guard let type = type(of: entity) as? DatabaseEntity.Type else {
            return false
        }
        let table = type.tableName
        let idKey = registry.idKey(ofTable: table)
        var values: [String: DatabaseValue] = [:]
        try entity.encodeStorage(into: &values)
        let oldID = entity.identityKey
        guard let newID = values[idKey], newID != oldID else {
            return false
        }
        precondition(objects[ObjectKey(table: table, id: newID)] == nil, "\(type) '\(newID)' is already loaded: an identifier can't be given twice")

        if writing {
            try db.execute(sql: "UPDATE \(table.quotedDatabaseIdentifier) SET \(idKey.quotedDatabaseIdentifier) = ? WHERE \(idKey.quotedDatabaseIdentifier) = ?", arguments: [newID, oldID])
            for other in registry.tables {
                for column in other.columns where column.references == table {
                    try db.execute(sql: "UPDATE \(other.name.quotedDatabaseIdentifier) SET \(column.name.quotedDatabaseIdentifier) = ? WHERE \(column.name.quotedDatabaseIdentifier) = ?", arguments: [newID, oldID])
                }
            }
            for join in registry.joinTables {
                if join.ownerTable == table {
                    try db.execute(sql: "UPDATE \(join.name.quotedDatabaseIdentifier) SET \(join.ownerKey.quotedDatabaseIdentifier) = ? WHERE \(join.ownerKey.quotedDatabaseIdentifier) = ?", arguments: [newID, oldID])
                }
                if join.targetTable == table {
                    try db.execute(sql: "UPDATE \(join.name.quotedDatabaseIdentifier) SET \(join.targetKey.quotedDatabaseIdentifier) = ? WHERE \(join.targetKey.quotedDatabaseIdentifier) = ?", arguments: [newID, oldID])
                }
            }
            if !isDetached {
                writtenRows[table, default: []].insert(oldID) // gone under its former identifier, for the view context
            }
        }

        // The graph follows: the identity map, the loaded objects naming it, the relationships read
        objects[ObjectKey(table: table, id: oldID)] = nil
        objects[ObjectKey(table: table, id: newID)] = entity
        entity.identityKey = newID
        let newValue = String.fromDatabaseValue(newID)
        var columnsByTable = [String: [String]]()
        for other in registry.tables {
            let columns = other.columns.filter { $0.references == table }.map(\.name)
            if !columns.isEmpty {
                columnsByTable[other.name] = columns
            }
        }
        for (key, object) in objects where !object.isDeleted && object !== entity {
            guard let columns = columnsByTable[key.table] else {
                continue
            }
            var stored = [String: DatabaseValue]()
            guard (try? object.encodeStorage(into: &stored)) != nil else {
                continue
            }
            let naming = columns.filter { stored[$0] == oldID }
            guard !naming.isEmpty else {
                continue
            }
            let isWritten = changes.contains { $0 === object }
            for column in naming {
                object.setStorageValue(newValue, forKey: column)
            }
            if isWritten {
                pending.removeAll { $0 === object } // noted by the change above: written by this flush
            } else if writing {
                object.didSaveStorage() // the database holds the new value already
                object.isDirty = false
                pending.removeAll { $0 === object }
            } // else written by the next flush, with the entity's first one
        }
        relatedIDs.removeAll()
        return writing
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
