import CoreData
import Foundation
import SQLite3
import Testing
@testable import DatabaseKitCoreData
import DatabaseKitCoreDataTestSupport

@MainActor
struct VacuumTests {

    @Test("the fragmentation is read from the header of a SQLite file")
    func fragmentationFromHeader() async throws {
        let storeURL = try await makeFragmentedStore()

        let fragmentation = try #require(StoreFragmentation(storeAt: storeURL))
        #expect(fragmentation.pageSize >= 512)
        #expect(fragmentation.pageCount > 0)
        #expect(fragmentation.freePageCount > 0)
        #expect(fragmentation.freeRatio > 0.5) // most items deleted

        let notSQLite = temporaryDirectory().appendingPathComponent("Store.sqlite")
        try Data("not a SQLite store".utf8).write(to: notSQLite)
        #expect(StoreFragmentation(storeAt: notSQLite) == nil)
        #expect(StoreFragmentation(storeAt: temporaryDirectory().appendingPathComponent("Missing.sqlite")) == nil)
    }

    @Test("a fragmented store is vacuumed as it opens, its items kept")
    func fragmentedStoreVacuumed() async throws {
        let storeURL = try await makeFragmentedStore()
        let sizeBefore = try fileSize(storeURL)

        let (database, logger, _) = makeFileDatabase(
            in: storeURL.deletingLastPathComponent(),
            storeOptions: .init(vacuum: .whenFragmented(minimumFreeRatio: 0.25, minimumFreeBytes: 0))
        )
        try database.setup()

        #expect(try fileSize(storeURL) < sizeBefore / 2)
        #expect(try await database.itemCount() == 10)
        #expect(logger.entries.contains { $0.message.hasPrefix("Store vacuumed") })
    }

    @Test("a store held by another connection opens as it is, not vacuumed")
    func heldStoreNotVacuumed() async throws {
        let storeURL = try await makeFragmentedStore()

        // Another process's connection, in the middle of a read
        var connection: OpaquePointer?
        #expect(sqlite3_open_v2(storeURL.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        #expect(sqlite3_exec(connection, "BEGIN; SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK)

        let (database, logger, _) = makeFileDatabase(
            in: storeURL.deletingLastPathComponent(),
            storeOptions: .init(vacuum: .whenFragmented(minimumFreeRatio: 0.25, minimumFreeBytes: 0))
        )
        #expect(try database.setup() == .loaded)
        #expect(try await database.itemCount() == 10)
        #expect(logger.errors.contains { $0.message.hasPrefix("Failed to vacuum") })
    }

    @Test("a store is not vacuumed below the thresholds, nor by default")
    func thresholdsAndDefault() async throws {
        let storeURL = try await makeFragmentedStore()
        let sizeBefore = try fileSize(storeURL)

        let (belowThresholds, logger, _) = makeFileDatabase(
            in: storeURL.deletingLastPathComponent(),
            storeOptions: .init(vacuum: .whenFragmented(minimumFreeRatio: 0.25, minimumFreeBytes: 1 << 40))
        )
        try belowThresholds.setup()
        #expect(!logger.entries.contains { $0.message.hasPrefix("Vacuuming") })
        try close(belowThresholds)

        let (byDefault, _, _) = makeFileDatabase(in: storeURL.deletingLastPathComponent())
        try byDefault.setup()
        #expect(try fileSize(storeURL) >= sizeBefore)
    }


    //---------------
    // MARK: Private
    //---------------

    /// A store file of 200 items, 190 of them deleted: closed, its free pages written in its header.
    private func makeFragmentedStore() async throws -> URL {
        let (database, _, storeURL) = makeFileDatabase()
        try database.setup()

        let payload = String(repeating: "x", count: 4_000)
        try await database.seedItems((0..<200).map { "\($0)-\(payload)" })
        try await database.enqueueBackgroundTaskAndSave { context in
            for item in try TestItem.fetch(in: context).dropFirst(10) {
                context.delete(item)
            }
        }
        try close(database)
        return storeURL
    }

    /// Removes the store from its coordinator: its write-ahead log checkpointed, the file free to reopen.
    private func close(_ database: TestDatabase) throws {
        let coordinator = database.persistentContainer.persistentStoreCoordinator
        for store in coordinator.persistentStores {
            try coordinator.remove(store)
        }
    }

    /// The size of a file, read again (`URL` caches its resource values).
    private func fileSize(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }
}
