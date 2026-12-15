import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// An entity's identifier changed (a local object given its server's): its row re-keyed, the rows naming it through a
/// to-one or a join table following, the loaded objects too.
@Suite("Identifier changes")
struct RekeyTests {

    let database = Database<TestSchema>.ephemeral(name: "RekeyTests-\(UUID().uuidString)")

    init() throws {
        try database.setup()
        try database.performAndSave { context throws in
            let folder = try TestFolder.create(id: "f_local", in: context)
            folder.name = "Inbox"
            for id in ["i1", "i2"] {
                try TestItem.create(id: id, in: context).folder = folder
            }
        }
    }

    @Test("A folder re-keyed: its row and its items' to-one follow, in the work and once reloaded")
    func rekeyReferenced() throws {
        try database.performAndSave { context throws in
            let folder = try TestFolder.fetch(id: "f_local", in: context)
            let item = try TestItem.fetch(id: "i1", in: context) // loaded, naming the folder
            folder.setStorageValue("f_server", forKey: TestFolder.idKey)
            try context.save()

            #expect(folder.id == "f_server")
            #expect(item.folder === folder)
            #expect(!context.hasChanges)
            #expect(try TestFolder.fetch(id: "f_server", in: context) === folder)
        }

        try database.perform { context throws in
            #expect(try TestFolder.fetchFirst(matching: .id("f_local"), in: context) == nil)
            let folder = try TestFolder.fetch(id: "f_server", in: context)
            #expect(folder.name == "Inbox")
            #expect(folder.items.map(\.id).sorted() == ["i1", "i2"])
            #expect(try TestItem.fetch(id: "i2", in: context).folder?.id == "f_server")
        }
    }

    @Test("An item re-keyed: its folder's to-many lists it under its new identifier")
    func rekeyReferencing() throws {
        try database.performAndSave { context throws in
            try TestItem.fetch(id: "i1", in: context).setStorageValue("i1_server", forKey: TestItem.idKey)
        }

        try database.perform { context throws in
            #expect(try TestFolder.fetch(id: "f_local", in: context).items.map(\.id).sorted() == ["i1_server", "i2"])
            #expect(try TestItem.fetchFirst(matching: .id("i1"), in: context) == nil)
        }
    }

    @Test("Re-keyed in the view context: saved, the objects re-keyed, the store's rows too")
    @MainActor
    func rekeyInTheViewContext() async throws {
        let context = database.viewContext
        let folder = try TestFolder.fetch(id: "f_local", in: context)
        folder.setStorageValue("f_server", forKey: TestFolder.idKey)
        try context.save()

        #expect(!context.hasChanges)
        let stored: [String] = try await database.enqueueBackgroundTask { context in
            try TestFolder.fetch(id: "f_server", in: context).items.map(\.id).sorted()
        }
        #expect(stored == ["i1", "i2"])
    }
}

/// The join tables follow an identifier change on either side.
@Suite("Identifier changes through join tables")
struct JoinRekeyTests {

    let database = Database<JoinSchema>.ephemeral(name: "JoinRekeyTests-\(UUID().uuidString)")

    init() throws {
        try database.setup()
        try database.performAndSave { context throws in
            let article = try JoinArticle.create(id: "a_local", in: context)
            let topic = try JoinTopic.create(id: "t_local", in: context)
            article.topics = [topic]
        }
    }

    @Test("A topic then an article re-keyed: the join table names both new identifiers")
    func rekeyBothSides() throws {
        try database.performAndSave { context throws in
            try JoinTopic.fetch(id: "t_local", in: context).setStorageValue("t_server", forKey: JoinTopic.idKey)
        }
        try database.performAndSave { context throws in
            try JoinArticle.fetch(id: "a_local", in: context).setStorageValue("a_server", forKey: JoinArticle.idKey)
        }

        try database.perform { context throws in
            #expect(try JoinArticle.fetch(id: "a_server", in: context).topics.map(\.id) == ["t_server"])
            #expect(try JoinTopic.fetch(id: "t_server", in: context).articles.map(\.id) == ["a_server"])
        }
    }
}
