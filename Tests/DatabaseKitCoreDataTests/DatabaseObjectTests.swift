import CoreData
import Foundation
import Testing
@testable import DatabaseKitCoreData
import DatabaseKitCoreDataTestSupport

@MainActor
struct DatabaseObjectTests {

    @Test("fetch(id:) uses the entity's id key")
    func fetchById() async throws {
        let (database, _) = try makeDatabase()
        try await database.seedItems(["i1", "i2"], folderNamed: "f1")
        let (itemName, folderName, found, none) = try database.perform { context in
            (
                try TestItem.fetch(id: "i1", in: context).name,
                try TestFolder.fetch(id: "f1", in: context).name,
                try TestItem.fetch(ids: ["i1", "i2", "missing"], in: context).count,
                try TestItem.fetch(ids: [], in: context).count
            )
        }
        #expect(itemName == "i1")
        #expect(folderName == "f1")
        #expect(found == 2)
        #expect(none == 0)
    }

    @Test("fetch(id:) reports a missing object with its entity and identifier")
    func notFound() async throws {
        let (database, _) = try makeDatabase()
        #expect(throws: DatabaseError.notFound(entity: "TestItem", id: "nope")) {
            try database.perform { context in
                _ = try TestItem.fetch(id: "nope", in: context)
            }
        }
    }

    @Test("fetchOrCreate finds then creates, once")
    func fetchOrCreate() async throws {
        let (database, _) = try makeDatabase()
        let sameObject = try database.perform { context -> Bool in
            let created = try TestFolder.fetchOrCreate(id: "f", in: context)
            created.name = "Folder"
            let found = try TestFolder.fetchOrCreate(id: "f", in: context)
            try context.save()
            return created === found
        }
        #expect(sameObject)
        let (count, name) = try database.perform { context in
            (try TestFolder.count(in: context), try TestFolder.fetch(id: "f", in: context).name)
        }
        #expect(count == 1)
        #expect(name == "Folder")
    }

    @Test("init(context:) inserts into a context of the entity's schema")
    func insertWithTypedContext() async throws {
        let (database, _) = try makeDatabase()
        let count = try database.perform { context -> Int in
            let folder = TestFolder(context: context)
            folder.a_id = "typed"
            folder.name = "Typed"
            try context.save()
            return try TestFolder.count(matching: .id("typed"), in: context)
        }
        #expect(count == 1)
    }

    @Test("a typed Request fetches, counts and drives a FetchController")
    @MainActor
    func typedRequest() async throws {
        let (database, _) = try makeDatabase()
        try database.performAndSave { context in
            for (name, score) in [("a", 3.0), ("b", 1.0), ("c", 2.0)] {
                let item = TestItem(context: context)
                item.id = name
                item.name = name
                item.score = score
                item.createdAt = .now
            }
        }
        let context = database.viewContext
        let request = Request<TestItem>(matching: .score(.greaterThan(1)), sortedBy: [.score])
        #expect(try TestItem.fetch(request: request, in: context).map(\.name) == ["c", "a"])
        #expect(try TestItem.fetchFirst(request: request, in: context)?.name == "c")
        #expect(try TestItem.count(request: request.limited(to: 1), in: context) == 2, "a count ignores the limit")
        #expect(TestItem.fetchOrEmpty(request: request.sorted(by: [.score.descending]), in: context).map(\.name) == ["a", "c"])
        #expect(try TestItem.fetch(request: request.filtered(by: .name("a")), in: context).map(\.name) == ["a"])
        #expect(try TestItem.fetch(request: Request(sortedBy: [.name], limit: 2), in: context).map(\.name) == ["a", "b"])

        let controller = FetchController(request, in: database, coalescingInterval: 0)
        #expect(controller.results.map(\.name) == ["c", "a"])
    }

    @Test("typed fetches filter, sort, limit and count")
    func typedFetches() async throws {
        let (database, _) = try makeDatabase()
        try await database.enqueueBackgroundTaskAndSave { context in
            for (index, name) in ["b", "a", "c"].enumerated() {
                let item = TestItem(context: context.nsContext)
                item.id = name; item.name = name; item.createdAt = .now
                item.score = Double(index)
                item.kind = index == 2 ? .archived : .plain
            }
        }
        let context = database.viewContext
        #expect(try TestItem.fetch(sortedBy: [.name], in: context).map(\.name) == ["a", "b", "c"])
        #expect(try TestItem.fetch(matching: .score(.greaterThan(0)), sortedBy: [.score.descending], in: context).map(\.name) == ["c", "a"])
        #expect(try TestItem.fetch(matching: [.kind(.plain), .name(.in(["a", "b"]))], in: context).count == 2)
        #expect(try TestItem.fetchFirst(matching: .kind(.archived), in: context)?.name == "c")
        #expect(try TestItem.fetch(sortedBy: [.score], limit: 1, in: context).map(\.name) == ["b"])
        #expect(try TestItem.count(matching: TestItem.kind == .plain, in: context) == 2)
        #expect(TestItem.fetchOrEmpty(matching: .name("a"), in: context).count == 1)
        #expect(TestItem.fetchFirstOrNil(matching: .name("zzz"), in: context) == nil)
    }

    @Test("update(with:) sets values by key and calls didUpdate")
    func updateWithValues() async throws {
        let (database, _) = try makeDatabase()
        let item = TestItem(context: database.viewContext.nsContext)
        item.id = "u"; item.name = "u"; item.createdAt = .now
        item.update(with: ["name": "updated", "score": 7.0])
        #expect(item.name == "updated")
        #expect(item.score == 7)
        #expect(item.didUpdateCount == 1)
    }

    @Test("the raw predicate escape hatch still works")
    func rawPredicates() async throws {
        let (database, _) = try makeDatabase()
        try await database.seedItems(["x", "y"])
        let context = database.viewContext
        #expect(TestItem.fetchOrEmpty(matching: NSPredicate(format: "name == %@", "x"), in: context).count == 1)
        #expect(TestItem.fetchFirstOrNil(matching: NSPredicate(format: "name == %@", "y"), in: context)?.name == "y")
    }
}

extension DatabaseObjectTests {

    @Test("fetchOrEmpty takes a sort and a limit without a query")
    func fetchOrEmptySortedAndLimited() async throws {
        let (database, _) = try makeDatabase()
        try await database.seedItems(["c", "a", "b"])
        let context = database.viewContext
        #expect(TestItem.fetchOrEmpty(sortedBy: [.name], limit: 2, in: context).map(\.name) == ["a", "b"])
        #expect(TestItem.fetchOrEmpty(matching: .all, sortedBy: [.name], in: context).map(\.name) == ["a", "b", "c"])
        #expect(TestItem.fetchOrEmpty(matching: .name(.notEqual("a")), sortedBy: [.name.descending], limit: 1, in: context).map(\.name) == ["c"])
    }
}
