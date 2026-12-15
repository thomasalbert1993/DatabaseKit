import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// The view context on GRDB: its objects stay valid across `await`s, it reads lazily, saves its
/// changes in a transaction of its own (at the latest before it next reads), and is refreshed when
/// a work's write commits, as Core Data merges a background save.
@MainActor
struct ViewContextTests {

    let database = Database<TestSchema>.ephemeral(name: "ViewContextTests-\(UUID().uuidString)")

    init() throws {
        try database.setup()
        try database.performAndSave { context throws in
            let folder = try TestFolder.create(id: "f1", in: context)
            folder.name = "Inbox"
            let other = try TestFolder.create(id: "f2", in: context)
            other.name = "Archive"
            for (index, name) in ["c", "a", "b"].enumerated() {
                let item = try TestItem.create(id: "i\(index)", in: context)
                item.name = name
                item.order = index
                item.folder = folder
            }
        }
    }

    private func itemIDs(_ folder: TestFolder) -> [String] {
        folder.items.map(\.id).sorted()
    }


    //-------------------
    // MARK: Lifetime
    //-------------------

    @Test("An entity of the view context reads its to-one and to-many relationships after an await")
    func entitiesOutliveAwaits() async throws {
        let context = database.viewContext
        let item = try TestItem.fetch(id: "i0", in: context)
        await Task.yield()
        let count = try await database.enqueueBackgroundTask { context in
            try TestItem.count(in: context)
        }
        #expect(count == 3)
        #expect(!item.isZombie)
        let folder = try #require(item.folder)
        #expect(folder.name == "Inbox")
        #expect(itemIDs(folder) == ["i0", "i1", "i2"])
        #expect(folder.items.first { $0.id == "i0" } === item)
        #expect(database.viewContext.graph === context.graph)
        #expect(context.isViewContext)
    }

    @Test("clear() replaces the view context: the former one's objects are zombies")
    func clearReplacesTheViewContext() throws {
        let former = database.viewContext
        let item = try TestItem.fetch(id: "i0", in: former)
        try database.clear()
        #expect(item.isZombie)
        let current = database.viewContext
        #expect(current.graph !== former.graph)
        #expect(try TestItem.count(in: current) == 0)
    }

    @Test("The raw connection: db throws in the view context, withConnection reads")
    func rawConnection() throws {
        let context = database.viewContext
        #expect(throws: DatabaseError.connectionUnavailable) {
            _ = try context.db
        }
        let count = try context.withConnection { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM TestItem")
        }
        #expect(count == 3)
    }


    //-------------------
    // MARK: Saving
    //-------------------

    @Test("save() writes the view context's changes, seen by a background read; it has no changes after")
    func saveWrites() async throws {
        let context = database.viewContext
        let item = try TestItem.fetch(id: "i0", in: context)
        item.name = "renamed"
        let created = try TestItem.create(id: "new", in: context)
        created.folder = try TestFolder.fetch(id: "f2", in: context)
        #expect(context.hasChanges)
        try context.save()
        #expect(!context.hasChanges)
        #expect(!created.isInserted)
        let (name, folder) = try await database.enqueueBackgroundTask { context in
            (try TestItem.fetch(id: "i0", in: context).name, try TestItem.fetch(id: "new", in: context).folder?.id)
        }
        #expect(name == "renamed")
        #expect(folder == "f2")
        #expect(item.name == "renamed")
    }

    @Test("A deletion in the view context is saved; the object is a zombie")
    func deleteSaves() throws {
        let context = database.viewContext
        let item = try TestItem.fetch(id: "i1", in: context)
        context.delete(item)
        try context.save()
        #expect(item.isZombie)
        let exists = try database.perform { context in
            try TestItem.exists(matching: .id("i1"), in: context)
        }
        #expect(!exists)
    }

    @Test("A query with pending changes writes them first: saved, as if save() ran")
    func queryWritesPendingChanges() throws {
        let context = database.viewContext
        let created = try TestItem.create(id: "new", in: context)
        created.name = "pending"
        #expect(context.hasChanges)
        let names = try TestItem.fetch(matching: .name("pending"), in: context)
        #expect(names.first === created)
        #expect(!context.hasChanges)
        let saved = try database.perform { context in
            try TestItem.fetchFirst(matching: .id("new"), in: context)?.name
        }
        #expect(saved == "pending")
    }

    @Test("A failed save keeps the changes pending and writes nothing")
    func failedSaveKeepsChanges() throws {
        let context = database.viewContext
        let created = try TestItem.create(id: "new", in: context)
        created.name = "pending"
        // A row with the same identifier, written behind the view context's back
        try database.performAndSave { context in
            _ = try TestItem.create(id: "new", in: context)
        }
        #expect(throws: (any Error).self) {
            try context.save()
        }
        #expect(context.hasChanges)
        #expect(created.isInserted)
    }


    //-------------------
    // MARK: Refresh
    //-------------------

    @Test("A background write refreshes the view context: an update read again, a deletion a zombie, an insert in the to-many")
    func backgroundWriteRefreshes() async throws {
        let context = database.viewContext
        let folder = try TestFolder.fetch(id: "f1", in: context)
        let updated = try TestItem.fetch(id: "i0", in: context)
        let deleted = try TestItem.fetch(id: "i1", in: context)
        #expect(itemIDs(folder) == ["i0", "i1", "i2"])

        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.fetch(id: "i0", in: context).name = "updated"
            context.delete(try TestItem.fetch(id: "i1", in: context))
            let inserted = try TestItem.create(id: "i9", in: context)
            inserted.folder = try TestFolder.fetch(id: "f1", in: context)
        }
        await database.refreshedViewContext()

        #expect(updated.name == "updated")
        #expect(!updated.isZombie)
        #expect(deleted.isZombie)
        #expect(itemIDs(folder) == ["i0", "i2", "i9"])
        #expect(!context.hasChanges)
    }

    @Test("A write on the main thread refreshes the view context before it returns")
    func mainThreadWriteRefreshesAtOnce() throws {
        let context = database.viewContext
        let item = try TestItem.fetch(id: "i2", in: context)
        let folder = try TestFolder.fetch(id: "f2", in: context)
        #expect(folder.items.isEmpty)
        try database.performAndSave { context in
            let item = try TestItem.fetch(id: "i2", in: context)
            item.score = 4.5
            item.folder = try TestFolder.fetch(id: "f2", in: context)
        }
        #expect(item.score == 4.5)
        #expect(item.folder === folder)
        #expect(folder.items.map(\.id) == ["i2"])
    }

    @Test("The rows changed without the work's objects — a batch delete, a foreign key set to NULL — are read again")
    func unknownRowsAreRevalidated() async throws {
        let context = database.viewContext
        let items = try TestItem.fetch(in: context)
        let folder = try TestFolder.fetch(id: "f1", in: context)
        #expect(items.allSatisfy { $0.folder === folder })

        // The folder's row deleted: the items' column set to NULL by the foreign key
        try await database.enqueueBackgroundTaskAndSave { context in
            context.delete(try TestFolder.fetch(id: "f1", in: context))
        }
        await database.refreshedViewContext()
        #expect(folder.isZombie)
        #expect(items.allSatisfy { $0.folder == nil && !$0.isZombie })

        // Rows deleted by a batch, never loaded in the work
        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.deleteAll(in: context)
        }
        await database.refreshedViewContext()
        #expect(items.allSatisfy { $0.isZombie })
        #expect(try TestItem.count(in: context) == 0)
    }

    @Test("An object with pending changes keeps them through a refresh")
    func pendingChangesSurviveRefresh() async throws {
        let context = database.viewContext
        let item = try TestItem.fetch(id: "i0", in: context)
        item.name = "mine"
        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.fetch(id: "i0", in: context).name = "theirs"
        }
        await database.refreshedViewContext()
        #expect(item.name == "mine")
        #expect(context.hasChanges)
        try context.save()
        let saved = try database.perform { context in
            try TestItem.fetch(id: "i0", in: context).name
        }
        #expect(saved == "mine")
    }

    @Test("A many-to-many changed by a work is read again")
    func joinChangeRefreshes() async throws {
        let database = Database<JoinSchema>.ephemeral(name: "ViewContextJoin-\(UUID().uuidString)")
        try database.setup()
        try database.performAndSave { context in
            _ = try JoinArticle.create(id: "a", in: context)
            _ = try JoinTopic.create(id: "t1", in: context)
            _ = try JoinTopic.create(id: "t2", in: context)
        }
        let context = database.viewContext
        let article = try JoinArticle.fetch(id: "a", in: context)
        #expect(article.topics.isEmpty)
        try await database.enqueueBackgroundTaskAndSave { context in
            try JoinArticle.fetch(id: "a", in: context).topics = try JoinTopic.fetch(in: context)
        }
        await database.refreshedViewContext()
        #expect(article.topics.map(\.id).sorted() == ["t1", "t2"])

        // Written by the view context itself, at once
        article.topics = []
        #expect(!context.hasChanges)
        let stored = try await database.enqueueBackgroundTask { context in
            try JoinArticle.fetch(id: "a", in: context).topics.count
        }
        #expect(stored == 0)
    }

    @Test("A store on a file (a pool of connections) reads and refreshes the same way")
    func fileStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ViewContextTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Store.sqlite")
        let database = Database<TestSchema>(configuration: DatabaseConfiguration(name: "ViewContextFile", storage: .persistent(url: url)))
        try database.setup()
        try await database.enqueueBackgroundTaskAndSave { context in
            let folder = try TestFolder.create(id: "f", in: context)
            try TestItem.create(id: "i", in: context).folder = folder
        }
        let context = database.viewContext
        let folder = try TestFolder.fetch(id: "f", in: context)
        await Task.yield()
        #expect(folder.items.map(\.id) == ["i"])
        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.create(id: "j", in: context).folder = try TestFolder.fetch(id: "f", in: context)
        }
        await database.refreshedViewContext()
        #expect(folder.items.map(\.id).sorted() == ["i", "j"])
        folder.name = "saved"
        try context.save()
        let name = try await database.enqueueBackgroundTask { context in
            try TestFolder.fetch(id: "f", in: context).name
        }
        #expect(name == "saved")
    }
}
