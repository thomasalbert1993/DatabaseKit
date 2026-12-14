import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// The database over a store file: the seed copied in place, the export, the clearing, the
/// failures logged.
struct DatabaseTests {

    private func temporaryURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("grdbkit-\(UUID().uuidString)-\(name).sqlite")
    }

    @Test("A persistent store is created with its schema, written, reopened, exported as a seed and seeded from")
    func persistentStoreAndSeed() throws {
        let url = temporaryURL("store")
        let database = Database<TestSchema>(configuration: DatabaseConfiguration(name: "Test", storage: .persistent(url: url)))
        defer { try? FileManager.default.removeItem(at: url) }
        try database.setup()
        try database.performAndSave { context throws in
            try TestItem.create(id: "i1", in: context).name = "Persisted"
        }
        #expect(FileManager.default.fileExists(atPath: url.path))

        let reopened = Database<TestSchema>(configuration: DatabaseConfiguration(name: "Test", storage: .persistent(url: url)))
        try reopened.setup()
        let name = try reopened.perform { context throws in try TestItem.fetch(id: "i1", in: context).name }
        #expect(name == "Persisted")

        let seedURL = temporaryURL("seed")
        defer { try? FileManager.default.removeItem(at: seedURL) }
        try reopened.exportStore(to: seedURL)
        #expect(FileManager.default.fileExists(atPath: seedURL.path))

        let seededURL = temporaryURL("seeded")
        defer { try? FileManager.default.removeItem(at: seededURL) }
        let logger = RecordingLogger()
        let seeded = Database<TestSchema>(configuration: DatabaseConfiguration(name: "Seeded", storage: .persistent(url: seededURL), seedStoreURL: seedURL, logger: logger))
        try seeded.setup()
        let seededName = try seeded.perform { context throws in try TestItem.fetch(id: "i1", in: context).name }
        #expect(seededName == "Persisted")
        #expect(logger.entries.contains { $0.message.hasPrefix("Seeded the store") })

        // Cleared: the file recreated, seeded again
        try seeded.performAndSave { context throws in
            try TestItem.create(id: "i2", in: context)
        }
        try seeded.clear()
        let ids = try seeded.perform { context throws in try TestItem.fetch(sortedBy: [.id], in: context).map(\.id) }
        #expect(ids == ["i1"])
    }

    @Test("Clearing calls the hooks and posts its notification; a database not set up throws")
    func clearingHooksAndState() throws {
        final class Flags: @unchecked Sendable { var willClear = 0; var didClear = 0; var posted = 0 }
        let flags = Flags()
        let database = Database<TestSchema>(configuration: DatabaseConfiguration(
            name: "Hooks",
            storage: .ephemeral,
            willClear: { flags.willClear += 1 },
            didClear: { flags.didClear += 1 }
        ))
        #expect(throws: DatabaseError.notSetUp) {
            try database.perform { _ in }
        }
        #expect(throws: DatabaseError.notSetUp) {
            try database.clear()
        }
        try database.setup()
        #expect(try database.setup() == .loaded)
        // Filtered in the closure: corelibs Foundation doesn't match a non-NSObject sender given as `object:`
        let observer = NotificationCenter.default.addObserver(forName: Database<TestSchema>.didClearNotification, object: nil, queue: nil) { notification in
            if (notification.object as AnyObject) === database {
                flags.posted += 1
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try database.clear()
        #expect(flags.willClear == 1 && flags.didClear == 1 && flags.posted == 1)
        #expect(database.currentStoreEpoch == 2)
    }

    @Test("A logged fetch that fails returns empty and logs the failure")
    func loggedFailures() throws {
        let logger = RecordingLogger()
        let database = Database<TestSchema>.ephemeral(logger: logger)
        try database.setup()
        try database.perform { context throws in
            let items = TestItem.fetchOrEmpty(sql: "SELECT * FROM nowhere", in: context)
            #expect(items.isEmpty)
            #expect(TestItem.fetchFirstOrNil(id: "missing", in: context) == nil)
        }
        #expect(logger.errors.count == 1 && logger.errors.first?.message == "Failed to fetch TestItem")
    }

    @Test("An unsafe context on a bare connection runs the typed APIs")
    func unsafeContext() throws {
        let queue = try DatabaseQueue()
        var migrator = DatabaseMigrator()
        TestSchema.migrate(&migrator)
        try migrator.migrate(queue)
        try queue.write { db in
            let context = DatabaseContext<TestSchema>(unsafe: db)
            try TestItem.create(id: "i1", in: context).name = "Bare"
            try context.save()
        }
        let name = try queue.read { db in
            try TestItem.fetch(id: "i1", in: DatabaseContext<TestSchema>(unsafe: db, readOnly: true)).name
        }
        #expect(name == "Bare")
    }
}
