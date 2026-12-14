import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// The relationships: a to-one by its column, a to-many by the targets' column, read through the
/// graph and queried through the target's queries.
struct RelationshipTests {

    let database = Database<TestSchema>.ephemeral()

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
                item.order = 3 - index
                item.folder = folder
            }
            let loose = try TestItem.create(id: "loose", in: context)
            loose.name = "loose"
        }
    }

    @Test("A to-one reads the target through the graph, the same object as a fetch; its column holds the identifier")
    func toOne() throws {
        try database.perform { context throws in
            let item = try TestItem.fetch(id: "i0", in: context)
            let folder = try TestFolder.fetch(id: "f1", in: context)
            #expect(item.folder === folder)
            #expect(item.stored.folder == "f1")
            #expect(try TestItem.fetch(id: "loose", in: context).folder == nil)
        }
    }

    @Test("A to-many reads its targets by their column, sorted by the target's order; a change on a target is seen")
    func toMany() throws {
        try database.performAndSave { context throws in
            let folder = try TestFolder.fetch(id: "f1", in: context)
            #expect(folder.items.map(\.name) == ["b", "a", "c"]) // by `order`: 1, 2, 3
            #expect(folder.itemsDescending.map(\.name) == ["c", "a", "b"], "`orderedBy:` orders in SQL")
            let moved = try TestItem.fetch(id: "i0", in: context)
            moved.folder = try TestFolder.fetch(id: "f2", in: context)
            #expect(folder.items.map(\.name) == ["b", "a"])
            #expect(try TestFolder.fetch(id: "f2", in: context).items.map(\.name) == ["c"])
            let created = try TestItem.create(id: "new", in: context)
            created.folder = folder
            created.order = 0
            #expect(folder.items.map(\.name) == ["", "b", "a"]) // the pending insert seen
        }
    }

    @Test("A to-one is queried by target, by nullability and through the target's query")
    func toOneQueries() throws {
        try database.perform { context throws in
            let folder = try TestFolder.fetch(id: "f1", in: context)
            #expect(try TestItem.count(matching: .folder(folder), in: context) == 3)
            #expect(try TestItem.count(matching: .folder(.isNil), in: context) == 1)
            #expect(try TestItem.count(matching: .folder(.name("Inbox")), in: context) == 3)
            #expect(try TestItem.count(matching: .folder(.name("Archive")), in: context) == 0)
            #expect(try TestItem.fetch(matching: TestItem.folder == folder && TestItem.name == "a", in: context).map(\.id) == ["i1"])
        }
    }

    @Test("A to-many is queried with collection matches: any, none, count")
    func toManyQueries() throws {
        try database.perform { context throws in
            #expect(try TestFolder.fetch(matching: .items(.any(.name("a"))), in: context).map(\.id) == ["f1"])
            #expect(try TestFolder.fetch(matching: .items(.none(.name("a"))), in: context).map(\.id) == ["f2"])
            #expect(try TestFolder.fetch(matching: .items(.count(.greaterThan(2))), in: context).map(\.id) == ["f1"])
            #expect(try TestFolder.fetch(matching: .items(.isEmpty), in: context).map(\.id) == ["f2"])
            #expect(try TestFolder.fetch(matching: .items(.isNotEmpty), in: context).map(\.id) == ["f1"])
        }
    }

    @Test("A to-many assignment writes the targets' column")
    func toManyAssignment() throws {
        try database.performAndSave { context throws in
            let folder = try TestFolder.fetch(id: "f2", in: context)
            let items = try TestItem.fetch(ids: ["i0", "loose"], in: context)
            folder.update(with: [.items(items)])
            #expect(Set(folder.items.map(\.id)) == ["i0", "loose"])
            #expect(try TestFolder.fetch(id: "f1", in: context).items.map(\.id) == ["i2", "i1"])
        }
        let folderID = try database.perform { context throws in try TestItem.fetch(id: "loose", in: context).folder?.id }
        #expect(folderID == "f2")
    }

    @Test("Deleting a target nullifies the column of the objects pointing to it")
    func deletionNullifies() throws {
        try database.performAndSave { context throws in
            try TestFolder.deleteAll(matching: .id("f1"), in: context)
        }
        try database.perform { context throws in
            #expect(try TestItem.fetch(id: "i0", in: context).folder == nil)
            #expect(try TestItem.count(matching: .folder(.isNil), in: context) == 4)
        }
    }
}
