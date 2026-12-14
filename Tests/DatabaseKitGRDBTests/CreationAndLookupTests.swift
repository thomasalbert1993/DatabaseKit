import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// Objects created, looked up, changed and deleted through the typed APIs, on the test model.
struct CreationAndLookupTests {

    let database = Database<TestSchema>.ephemeral()

    init() throws {
        try database.setup()
    }

    @Test("An object is created with its identifier, didCreate() told once the identifier is set, and found again")
    func createAndFetch() throws {
        try database.performAndSave { context throws in
            let item = try TestItem.create(id: "i1", in: context)
            #expect(item.didCreateCount == 1 && item.idSeenByDidCreate == "i1")
            item.name = "First"
            item.order = 3
            item.kind = .urgent
            item.position = TestItem.Position(bar: 4, beat: 2)
            item.labels = ["a", "b"]
            #expect(item.isInserted && item.isDirty)
        }
        try database.perform { context throws in
            let item = try TestItem.fetch(id: "i1", in: context)
            #expect(item.name == "First" && item.order == 3 && item.kind == .urgent && item.position == TestItem.Position(bar: 4, beat: 2) && item.labels == ["a", "b"])
            #expect(item.stored.kind == "urgent" && item.stored.order == 3 && item.stored.position == "4-2")
            #expect(!item.isInserted && !item.isDirty)
            #expect(try TestItem.fetchFirst(id: "missing", in: context) == nil)
            #expect(throws: DatabaseError.notFound(entity: "TestItem", id: "missing")) {
                try TestItem.fetch(id: "missing", in: context)
            }
        }
    }

    @Test("A second object with the identifier is refused; fetchOrCreate tells an inserted object from an existing one")
    func identifiers() throws {
        try database.performAndSave { context throws in
            try TestItem.create(id: "i1", in: context)
            #expect(throws: DatabaseError.alreadyExists(entity: "TestItem", id: "i1")) {
                try TestItem.create(id: "i1", in: context)
            }
            let (existing, inserted) = try TestItem.fetchOrInsert(id: "i1", in: context)
            #expect(!inserted && existing.didCreateCount == 1)
            let created = try TestItem.fetchOrCreate(id: "i2", in: context)
            #expect(created.didCreateCount == 1)
            #expect(try TestItem.count(in: context) == 2)
        }
    }

    @Test("The same row is one object in a context: the identity map, the pending changes seen by the queries")
    func identityMap() throws {
        try database.performAndSave { context throws in
            let item = try TestItem.create(id: "i1", in: context)
            item.name = "Pending"
            let fetched = try TestItem.fetch(matching: .name("Pending"), in: context)
            #expect(fetched.count == 1 && fetched.first === item)
            #expect(try TestItem.fetch(id: "i1", in: context) === item)
        }
    }

    @Test("A write that throws rolls everything back")
    func rollback() throws {
        struct Failure: Error { }
        #expect(throws: Failure.self) {
            try database.performAndSave { context throws in
                try TestItem.create(id: "i1", in: context)
                throw Failure()
            }
        }
        let count = try database.perform { context throws in try TestItem.count(in: context) }
        #expect(count == 0)
    }

    @Test("update(with:) writes typed values and relationships, then calls didUpdate() once")
    func updateWithAssignments() throws {
        try database.performAndSave { context throws in
            let folder = try TestFolder.create(id: "f1", in: context)
            let item = try TestItem.create(id: "i1", in: context)
            item.update(with: [.name("Edited"), .order(7), .kind(.archived), .note("n"), .folder(folder), .labels(["x"])])
            #expect(item.didUpdateCount == 1)
            #expect(item.name == "Edited" && item.order == 7 && item.kind == .archived && item.note == "n" && item.folder === folder && item.labels == ["x"])
            item.update(with: [.kind(stored: "unknown"), .folder(nil)])
            #expect(item.kind == .plain && item.stored.kind == "unknown" && item.folder == nil)
            #expect(TestItem.AttributeAssignment.values([.order(3), .note(nil)])["a_order"] as? Int32 == 3)
        }
    }

    @Test("Objects are deleted one by one or by query, the loaded ones marked, the rows gone")
    func deletion() throws {
        try database.performAndSave { context throws in
            for index in 0..<3 {
                let item = try TestItem.create(id: "i\(index)", in: context)
                item.order = index
            }
        }
        try database.performAndSave { context throws in
            let first = try TestItem.fetch(id: "i0", in: context)
            context.delete(first)
            #expect(first.isDeleted && first.isZombie)
            #expect(try TestItem.fetchFirst(id: "i0", in: context) == nil)
            try TestItem.deleteAll(matching: .order(2), in: context)
            #expect(try TestItem.count(in: context) == 1)
            try TestItem.delete(ids: ["i1"], in: context)
            #expect(try TestItem.count(in: context) == 0)
        }
    }

    @Test("An object kept past its work is a zombie")
    func zombies() throws {
        var kept: TestItem?
        try database.performAndSave { context throws in
            kept = try TestItem.create(id: "i1", in: context)
        }
        #expect(kept?.isZombie == true && kept?.nilIfZombie == nil)
    }

    @Test("References cross works, resolved in another context")
    func references() throws {
        let reference = try database.performAndSave { context throws in
            try TestItem.create(id: "i1", in: context).reference
        }
        try database.perform { context throws in
            #expect(try reference.resolve(in: context)?.id == "i1")
            #expect(try [reference, DatabaseObjectReference<TestItem>(id: "missing")].resolve(in: context).map(\.id) == ["i1"])
        }
    }

    @Test("Batch insert and update write typed rows, the loaded objects seeing the change")
    func batches() throws {
        try database.performAndSave { context throws in
            try TestItem.insert([[.id("a"), .name("A"), .order(1)], [.id("b"), .name("B"), .order(2)]], in: context)
            #expect(try TestItem.count(in: context) == 2)
            let a = try TestItem.fetch(id: "a", in: context)
            try TestItem.update(matching: .order(.greaterOrEqual(1)), set: [.isDone(true)], in: context)
            #expect(a.isDone)
            #expect(try TestItem.count(matching: .isDone(true), in: context) == 2)
            try TestItem.update(ids: ["b"], set: [.name("Bee")], in: context)
            #expect(try TestItem.fetch(id: "b", in: context).name == "Bee")
        }
    }

    @Test("Background tasks run on fresh contexts and return values")
    func backgroundTasks() async throws {
        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.create(id: "i1", in: context).name = "Async"
        }
        let name = try await database.enqueueBackgroundTask { context in
            try TestItem.fetch(id: "i1", in: context).name
        }
        #expect(name == "Async")
    }

    @Test("Clearing empties the store, the schema recreated")
    func clearing() throws {
        try database.performAndSave { context throws in
            try TestItem.create(id: "i1", in: context)
        }
        try database.clear()
        let count = try database.perform { context throws in try TestItem.count(in: context) }
        #expect(count == 0)
        try database.performAndSave { context throws in
            try TestItem.create(id: "i1", in: context) // the table is there
        }
    }
}
