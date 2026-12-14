import Foundation
import Synchronization
import GRDB

/// A GRDB store with a safe `clear()` and schema-typed contexts: the counterpart of AmphoraKit's
/// `Database` over SQLite without Core Data.
///
/// ```swift
/// let database = Database<LibrarySchema>(configuration: .init(name: "Library"))
/// try database.setup()
/// let titles = try await database.enqueueBackgroundTask { context in
///     try Book.fetch(matching: .shelfId(shelfId), in: context).map(\.title)
/// }
/// ```
///
/// Every task runs in a transaction of its own on a fresh context: a write
/// (`enqueueBackgroundTaskAndSave`, `performAndSave`) saves the context's changes when the task
/// returns and rolls everything back when it throws; a read (`enqueueBackgroundTask`, `perform`)
/// saves nothing and runs alongside the writes. SQLite has one writer: the writes run one after
/// the other whatever their label, which is kept for the callers written against AmphoraKit.
///
public final class Database<Schema: DatabaseSchema>: Sendable {

    /// The configuration the database was created with.
    public let configuration: DatabaseConfiguration

    /// The name of a background queue, kept for the callers written against AmphoraKit: the
    /// writes are serial whatever the label.
    public typealias Label = String

    /// Posted at the end of `clear()`, after `didClear`, with the database as object.
    public static var didClearNotification: Notification.Name {
        Notification.Name("DatabaseKitGRDB.Database.didClear")
    }

    /// The schema's migrations, registered on every store opened.
    private let registerMigrations: @Sendable (inout DatabaseMigrator) -> Void

    /// The schema's entities, read by the contexts' graphs.
    let registry: EntityRegistry

    /// Creates a database, not opened yet: `setup()` opens the store.
    public init(configuration: DatabaseConfiguration) where Schema: GRDBSchema {
        self.configuration = configuration
        self.registerMigrations = { migrator in Schema.migrate(&migrator) }
        self.registry = EntityRegistry.registry(for: Schema.self)
    }


    //-------------------
    // MARK: Setup
    //-------------------

    /// Opens the store and runs the schema's migrations. Idempotent: a second call returns
    /// `.loaded` and does nothing. Callable from any isolation context.
    ///
    /// - Throws: The error of the opening or of a migration.
    @discardableResult
    public func setup() throws -> SetupOutcome {
        try state.withLock { state in
            if state.writer != nil {
                return .loaded
            }
            try registry.validateRelations() // a typo in an `inverseKey:` fails here, not in a fetch
            var outcome = SetupOutcome.loaded
            do {
                state.writer = try openStore()
            }
            catch {
                guard let url = configuration.storeURL else {
                    throw error
                }
                configuration.logger?.error("Failed to open the store, destroying and recreating it", error)
                try destroyStore(at: url)
                state.writer = try openStore()
                outcome = .recreatedAfterLoadFailure
            }
            state.epoch += 1
            return outcome
        }
    }

    /// Whether `setup()` succeeded.
    public var isSetUp: Bool {
        state.withLock { $0.writer != nil }
    }

    /// The GRDB writer the store is open on: the escape hatch.
    ///
    /// - Throws: `DatabaseError.notSetUp`.
    public var writer: any DatabaseWriter {
        get throws {
            try state.withLock { state in
                guard let writer = state.writer else {
                    throw DatabaseError.notSetUp
                }
                return writer
            }
        }
    }

    /// How many times the store was opened: a task queued before a `clear()` is stale.
    public var currentStoreEpoch: Int {
        state.withLock { $0.epoch }
    }


    //-------------------
    // MARK: Tasks
    //-------------------

    /// Runs a task in a write transaction on a fresh context, and saves the context when it has
    /// changes. The transaction rolls back when the task throws.
    ///
    /// - Parameter label: Kept for AmphoraKit's callers: the writes are serial whatever the label.
    /// - Parameter priority: Kept for AmphoraKit's callers.
    /// - Parameter task: The work, given the context.
    ///
    /// - Throws: `DatabaseError.notSetUp`, or whatever the task or the save throws.
    public func enqueueBackgroundTaskAndSave<T: Sendable>(
        label: Label? = nil,
        priority: TaskPriority? = nil,
        _ task: @escaping @Sendable (DatabaseContext<Schema>) throws -> T
    ) async throws -> T {
        let writer = try self.writer
        return try await writer.write { [self] db in
            try runWrite(task, on: db)
        }
    }

    /// Runs a task in a read transaction on a fresh context, without saving. See
    /// `enqueueBackgroundTaskAndSave(label:priority:_:)`.
    public func enqueueBackgroundTask<T: Sendable>(
        label: Label? = nil,
        priority: TaskPriority? = nil,
        _ task: @escaping @Sendable (DatabaseContext<Schema>) throws -> T
    ) async throws -> T {
        let writer = try self.writer
        return try await writer.read { [self] db in
            try runRead(task, on: db)
        }
    }

    /// Runs a read now, concurrently with every other task: the same as `enqueueBackgroundTask`
    /// on GRDB, kept for AmphoraKit's callers.
    public func performInBackground<T: Sendable>(
        _ task: @escaping @Sendable (DatabaseContext<Schema>) throws -> T
    ) async throws -> T {
        try await enqueueBackgroundTask(task)
    }

    /// Runs a read synchronously on a fresh context and returns its value.
    public func perform<T>(_ task: (DatabaseContext<Schema>) throws -> T) throws -> T {
        let writer = try self.writer
        return try writer.read { [self] db in
            try runRead(task, on: db)
        }
    }

    /// Runs a write synchronously on a fresh context and saves it when it has changes.
    @discardableResult
    public func performAndSave<T>(_ task: (DatabaseContext<Schema>) throws -> T) throws -> T {
        let writer = try self.writer
        return try writer.write { [self] db in
            try runWrite(task, on: db)
        }
    }


    //-------------------
    // MARK: Clearing
    //-------------------

    /// Empties the store: every table dropped and created again by the migrations, the seed
    /// copied again when there is one. Calls `willClear` before and `didClear` after, then posts
    /// `didClearNotification`.
    ///
    /// - Throws: `DatabaseError.notSetUp`, or the error of the recreation.
    public func clear() throws {
        guard isSetUp else {
            throw DatabaseError.notSetUp
        }
        configuration.willClear?()
        try state.withLock { state in
            guard let writer = state.writer else {
                throw DatabaseError.notSetUp
            }
            if let url = configuration.storeURL {
                try writer.close()
                try destroyStore(at: url)
                state.writer = try openStore()
            } else {
                try writer.erase()
                var migrator = DatabaseMigrator()
                registerMigrations(&migrator)
                try migrator.migrate(writer)
            }
            state.epoch += 1
        }
        configuration.didClear?()
        NotificationCenter.default.post(name: Self.didClearNotification, object: self)
    }

    /// Writes what is saved to a single SQLite file (`VACUUM INTO`), without touching the open
    /// store: the file to bundle as a `seedStoreURL`.
    public func exportStore(to destinationURL: URL) throws {
        let writer = try self.writer
        try? FileManager.default.removeItem(at: destinationURL)
        // `VACUUM` refuses to run inside a transaction
        try writer.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO ?", arguments: [destinationURL.path])
        }
    }


    //---------------
    // MARK: Private
    //---------------

    private struct State {
        var writer: (any DatabaseWriter)?
        var epoch = 0
    }

    private let state = Mutex(State())

    private func openStore() throws -> any DatabaseWriter {
        var migrator = DatabaseMigrator()
        registerMigrations(&migrator)
        var grdbConfiguration = Configuration()
        grdbConfiguration.prepareDatabase { db in
            db.add(function: Self.regexpFunction)
        }
        if let url = configuration.storeURL {
            if let seed = configuration.seedStoreURL, !FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: seed, to: url)
                    configuration.logger?.info("Seeded the store from \(seed.lastPathComponent)")
                } catch {
                    configuration.logger?.error("Failed to seed the store", error)
                }
            }
            let pool = try DatabasePool(path: url.path, configuration: grdbConfiguration)
            try migrator.migrate(pool)
            return pool
        }
        let queue = try DatabaseQueue(configuration: grdbConfiguration)
        try migrator.migrate(queue)
        return queue
    }

    /// `DATABASEKIT_REGEXP(pattern, value)`: whether the value matches the regular expression, the
    /// function the `.matches` text operator renders to. Registered on every connection of a
    /// `Database`; a bare connection (`DatabaseContext(unsafe:)`) adds it itself when needed.
    public static var regexpFunction: DatabaseFunction {
        DatabaseFunction("DATABASEKIT_REGEXP", argumentCount: 2, pure: true) { values in
            guard let pattern = String.fromDatabaseValue(values[0]), let value = String.fromDatabaseValue(values[1]) else {
                return false
            }
            return value.range(of: pattern, options: .regularExpression) != nil
        }
    }

    private func destroyStore(at url: URL) throws {
        for suffix in ["", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    private func runWrite<T>(_ task: (DatabaseContext<Schema>) throws -> T, on db: GRDB.Database) throws -> T {
        let graph = EntityGraph(db: db, registry: registry, readOnly: false, logger: configuration.logger)
        graph.database = self
        defer { graph.invalidate() }
        let context = DatabaseContext(graph: graph, database: self)
        let result = try task(context)
        try graph.saveChanges()
        #if DEBUG
        if configuration.checksForeignKeys {
            try db.checkForeignKeys()
        }
        #endif
        return result
    }

    private func runRead<T>(_ task: (DatabaseContext<Schema>) throws -> T, on db: GRDB.Database) throws -> T {
        let graph = EntityGraph(db: db, registry: registry, readOnly: true, logger: configuration.logger)
        graph.database = self
        defer { graph.invalidate() }
        let context = DatabaseContext(graph: graph, database: self)
        let result = try task(context)
        try graph.saveChanges() // nothing to save: the failure of a read it met, rethrown
        return result
    }
}
