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
/// `viewContext` is the main actor's context, Core Data's view context: its objects stay valid as
/// long as the store, it saves with `save()`, and every write of a work refreshes it.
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
            state.hasViewContext = false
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
        let (result, changes) = try await writer.write { [self] db in
            try runWrite(task, on: db)
        }
        refreshViewContext(with: changes)
        return result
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
        let (result, changes) = try writer.write { [self] db in
            try runWrite(task, on: db)
        }
        refreshViewContext(with: changes)
        return result
    }


    //-------------------
    // MARK: View context
    //-------------------

    /// The main actor's context, Core Data's view context: its objects stay valid across `await`s
    /// and tasks, as long as the store. Made on the first request, once per opened store: after a
    /// `clear()` a new one replaces it, and the objects of the former are zombies, as Core Data's
    /// after a reset.
    ///
    /// The view context holds no connection. Its rules on GRDB:
    ///
    /// - It reads lazily: each lookup, relationship or fetch it needs runs a short synchronous
    ///   read of the store, on the main actor.
    /// - Its changes are tracked as a work's and `save()` commits them in one write transaction.
    ///   A query, a relationship read or a lookup of a row not loaded yet writes the pending
    ///   changes first, in the transaction it then reads in: they are written at the latest when
    ///   the context next reads, as if saved (Core Data includes them in its fetches unsaved).
    ///   A many-to-many change, or the rows of a batch delete not loaded, are written at once.
    /// - When a work's write commits, the context is refreshed on the main actor, as Core Data
    ///   merges a background save: the to-many relationships of the tables it touched are read
    ///   again, the loaded objects whose row changed reload their columns — those with pending
    ///   changes keep them — and those whose row is gone are deleted (zombies). A write made on
    ///   the main thread (`performAndSave`) refreshes it before returning; a write made elsewhere
    ///   schedules the refresh on the main actor — `refreshedViewContext()` awaits it. The writes
    ///   made through `writer` directly don't refresh it.
    @MainActor
    public var viewContext: DatabaseContext<Schema> {
        if let graph = viewContextBox.graph {
            if !graph.isInvalidated {
                return DatabaseContext(graph: graph, database: self)
            }
            graph.invalidate()
        }
        let epoch = currentStoreEpoch
        let store = EntityGraph.DetachedStore(
            writer: { [weak self] in
                guard let self else {
                    throw DatabaseError.notSetUp
                }
                return try self.writer
            },
            isCurrent: { [weak self] in
                self?.currentStoreEpoch == epoch
            }
        )
        let graph = EntityGraph(detached: store, registry: registry, logger: configuration.logger)
        graph.database = self
        graph.willSave = willSaveReporter
        viewContextBox.graph = graph
        state.withLock { $0.hasViewContext = true }
        return DatabaseContext(graph: graph, database: self)
    }

    /// Waits for the refreshes of the view context scheduled so far — by the writes of works that
    /// committed off the main thread — to be done: what a test awaits after a background write
    /// before reading the view context.
    public func refreshedViewContext() async {
        while let refresh = refreshes.withLock({ $0 }) {
            await refresh.value
            let isLatest = refreshes.withLock { latest in
                guard latest == refresh else {
                    return false
                }
                latest = nil
                return true
            }
            if isLatest {
                return
            }
        }
    }


    //-------------------
    // MARK: Saves
    //-------------------

    /// A handler of `observeWillSave(_:)`: the context about to save, and what it saves.
    public typealias WillSaveHandler = @Sendable (DatabaseContext<Schema>, ContextChanges) -> Void

    /// Registers a handler called whenever a context of the database is about to save, with what
    /// it saves — Core Data's `NSManagedObjectContextWillSave`:
    ///
    /// - a work's context at each of its `save()`s and when the work returns, with what it changed
    ///   since its last save (what a query's flush wrote already included);
    /// - the view context before each of its write transactions — its `save()`, and the flush of a
    ///   query, which commits too — with its pending changes.
    ///
    /// The handler runs in the write transaction, on the context's connection (the view context's
    /// on the main actor): what it changes in the context is written with the rest, and doesn't
    /// call it again. A batch delete, or a context made on a bare connection
    /// (`DatabaseContext(unsafe:)`), doesn't call it. The handler is kept as long as the database.
    ///
    /// - Parameter handler: The handler.
    public func observeWillSave(_ handler: @escaping WillSaveHandler) {
        state.withLock { $0.willSaveHandlers.append(handler) }
    }

    /// What the graphs of the database call before they save: the handlers, given the graph's context.
    private var willSaveReporter: (EntityGraph, ContextChanges) -> Void {
        { [weak self] graph, changes in
            guard let self else {
                return
            }
            let handlers = state.withLock { $0.willSaveHandlers }
            let context = DatabaseContext(graph: graph, database: self)
            for handler in handlers {
                handler(context, changes)
            }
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
            state.hasViewContext = false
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
        /// Whether the view context of the open store was made: the writes then refresh it.
        var hasViewContext = false
        /// The handlers of `observeWillSave(_:)`.
        var willSaveHandlers: [WillSaveHandler] = []
    }

    private let state = Mutex(State())

    /// The view context's graph, on the main actor.
    @MainActor
    private final class ViewContextBox {
        var graph: EntityGraph?

        nonisolated init() {
        }
    }

    private let viewContextBox = ViewContextBox()

    /// The last refresh of the view context scheduled on the main actor: each waits for the one
    /// before, so they apply in the order of the writes.
    private let refreshes = Mutex<Task<Void, Never>?>(nil)

    /// Refreshes the view context with what a committed write changed: at once when the write
    /// ran on the main thread, else on the main actor, after the refreshes scheduled before.
    private func refreshViewContext(with changes: StoreChanges) {
        guard !changes.isEmpty, state.withLock({ $0.hasViewContext }) else {
            return
        }
        let box = viewContextBox
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                box.graph?.merge(changes)
            }
            return
        }
        refreshes.withLock { latest in
            let previous = latest
            latest = Task { @MainActor in
                await previous?.value
                box.graph?.merge(changes)
            }
        }
    }

    private func openStore() throws -> any DatabaseWriter {
        var migrator = DatabaseMigrator()
        registerMigrations(&migrator)
        var grdbConfiguration = Configuration()
        grdbConfiguration.prepareDatabase { db in
            db.add(function: Self.regexpFunction)
            db.add(function: Self.foldFunction)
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

    /// `DATABASEKIT_FOLD(value, foldings)`: a text folded, its case (`1`) and/or diacritics (`2`) removed as Foundation
    /// folds them, the function the text operators with options render to (`.caseInsensitive`,
    /// `.diacriticInsensitive`, as Core Data's `[cd]`). Registered on every connection of a `Database`; a bare
    /// connection (`DatabaseContext(unsafe:)`) adds it itself when needed.
    public static var foldFunction: DatabaseFunction {
        DatabaseFunction("DATABASEKIT_FOLD", argumentCount: 2, pure: true) { values in
            guard let text = String.fromDatabaseValue(values[0]) else {
                return nil as String?
            }
            return TextFolding(rawValue: Int.fromDatabaseValue(values[1]) ?? 0).fold(text)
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

    /// Runs a write's task on a fresh context and saves it, and returns what it changed for the
    /// view context's refresh (handed over once the transaction committed).
    private func runWrite<T>(
        _ task: (DatabaseContext<Schema>) throws -> T,
        on db: GRDB.Database
    ) throws -> (T, StoreChanges) {
        let observer = ChangedRowsObserver()
        db.add(transactionObserver: observer)
        defer { db.remove(transactionObserver: observer) }
        let graph = EntityGraph(db: db, registry: registry, readOnly: false, logger: configuration.logger)
        graph.database = self
        graph.willSave = willSaveReporter
        defer { graph.invalidate() }
        let context = DatabaseContext(graph: graph, database: self)
        let result = try task(context)
        try graph.save()
        #if DEBUG
        if configuration.checksForeignKeys {
            try db.checkForeignKeys()
        }
        #endif
        let changes = StoreChanges(written: graph.writtenRows, observed: observer.rowIDs, registry: registry)
        return (result, changes)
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
