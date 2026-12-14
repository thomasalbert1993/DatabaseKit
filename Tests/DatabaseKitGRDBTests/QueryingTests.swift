import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// The typed queries rendered to SQL and run against the store.
struct QueryingTests {

    let database = Database<TestSchema>.ephemeral()
    let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        try database.setup()
        try database.performAndSave { [epoch] context throws in
            let rows: [(String, String, Int, Double, Bool, TestItem.Kind, String?, TestItem.Position?)] = [
                ("i1", "Alpha", 1, 0.5, false, .plain, nil, nil),
                ("i2", "beta", 2, 2.5, true, .urgent, "note", TestItem.Position(bar: 1, beat: 1)),
                ("i3", "Gamma", 3, 9, true, .archived, "other", TestItem.Position(bar: 2, beat: 4)),
            ]
            for (id, name, order, score, done, kind, note, position) in rows {
                let item = try TestItem.create(id: id, in: context)
                item.name = name
                item.order = order
                item.score = score
                item.isDone = done
                item.kind = kind
                item.note = note
                item.position = position
                item.createdAt = epoch.addingTimeInterval(Double(order))
                item.labels = order == 2 ? ["x"] : []
            }
        }
    }

    private func ids(_ query: TestItem.Query, sortedBy sorts: [TestItem.Sort] = [.order]) throws -> [String] {
        try database.perform { context throws in
            try TestItem.fetch(matching: query, sortedBy: sorts, in: context).map(\.id)
        }
    }

    @Test("The shorthand compares for equality, the matches render their operators")
    func comparisons() throws {
        #expect(try ids(.name("Alpha")) == ["i1"])
        #expect(try ids(.order(.greaterThan(1))) == ["i2", "i3"])
        #expect(try ids(.score(.between(1, 5))) == ["i2"])
        #expect(try ids(.order(.in([1, 3]))) == ["i1", "i3"])
        #expect(try ids(.order(.notIn([1, 3]))) == ["i2"])
        #expect(try ids(.isDone(true)) == ["i2", "i3"])
        #expect(try ids(.createdAt(.greaterThan(epoch.addingTimeInterval(1.5)))) == ["i2", "i3"])
        #expect(try ids(.createdAt(epoch.addingTimeInterval(1))) == ["i1"]) // the microseconds kept
    }

    @Test("The text operators are case-sensitive unless asked otherwise")
    func text() throws {
        #expect(try ids(.name(.contains("a"))) == ["i1", "i2", "i3"]) // "Alpha" ends with one
        #expect(try ids(.name(.contains("ET"))) == [])
        #expect(try ids(.name(.contains("ET", .caseInsensitive))) == ["i2"])
        #expect(try ids(.name(.hasPrefix("Al"))) == ["i1"])
        #expect(try ids(.name(.hasPrefix("al"))) == [])
        #expect(try ids(.name(.hasPrefix("al", .caseInsensitive))) == ["i1"])
        #expect(try ids(.name(.hasSuffix("ma"))) == ["i3"])
        #expect(try ids(.name(.like("*et?"))) == ["i2"])
        #expect(try ids(.name(.matches("^[A-Z]"))) == ["i1", "i3"])
        #expect(try ids(.name(.matches("^g", .caseInsensitive))) == ["i3"])
    }

    @Test("Optional attributes get nil checks and the wrapped comparisons; a nil shorthand is a nil check")
    func optionals() throws {
        #expect(try ids(.note(.isNil)) == ["i1"])
        #expect(try ids(.note(.isNotNil)) == ["i2", "i3"])
        #expect(try ids(.note(nil)) == ["i1"])
        #expect(try ids(.note("note")) == ["i2"])
        #expect(try ids(.position(.isNotNil)) == ["i2", "i3"])
    }

    @Test("Stored enums and storage-convertible values compare on their storage")
    func storedForms() throws {
        #expect(try ids(.kind(.urgent)) == ["i2"])
        #expect(try ids(.kind(.in([.plain, .archived]))) == ["i1", "i3"])
        #expect(try ids(.position(TestItem.Position(bar: 2, beat: 4))) == ["i3"])
        #expect(try ids(.labels(.isEmpty)) == ["i1", "i3"])
        #expect(try ids(.labels(.isNotEmpty)) == ["i2"])
    }

    @Test("Queries compose with the boolean operators, the expression form and the lists")
    func composition() throws {
        #expect(try ids(.isDone(true) && .kind(.urgent)) == ["i2"])
        #expect(try ids(.order(1) || .order(3)) == ["i1", "i3"])
        #expect(try ids(!.isDone(true)) == ["i1"])
        #expect(try ids(TestItem.score > 2 && TestItem.kind != .archived) == ["i2"])
        #expect(try ids(TestItem.order ~= [2, 3]) == ["i2", "i3"])
        #expect(try ids(TestItem.id == "i2") == ["i2"])
        #expect(try ids(TestItem.Query.all(of: [.isDone(true), .order(.lessThan(3))])!) == ["i2"])
        #expect(try ids(TestItem.Query.any(of: [.order(1), .order(3)])!) == ["i1", "i3"])
        #expect(TestItem.Query.all(of: []) == nil)
        #expect(try ids(.all) == ["i1", "i2", "i3"])
        #expect(try ids(.ids(["i3", "i1"])) == ["i1", "i3"])
    }

    @Test("A raw condition is wrapped as is")
    func raw() throws {
        #expect(try ids(TestItem.Query(unsafeSQL: "\"a_name\" LIKE ?", ["%mma"])) == ["i3"])
    }

    @Test("Sorts carry key, direction and string comparison")
    func sorts() throws {
        #expect(try ids(.all, sortedBy: [.order.descending]) == ["i3", "i2", "i1"])
        #expect(try ids(.all, sortedBy: [.name]) == ["i1", "i3", "i2"]) // binary: uppercase first
        #expect(try ids(.all, sortedBy: [.name.comparing(.caseInsensitive)]) == ["i1", "i2", "i3"])
        #expect(try ids(.all, sortedBy: [.isDone.descending, .score.descending]) == ["i3", "i2", "i1"])
        #expect(try database.perform { context throws in try TestItem.fetchFirst(matching: .all, sortedBy: [.score.descending], in: context)?.id } == "i3")
    }

    @Test("Requests bundle a query, a sort and a limit")
    func requests() throws {
        let request = Request<TestItem>(matching: .isDone(true), sortedBy: [.order.descending]).limited(to: 1)
        try database.perform { context throws in
            #expect(try TestItem.fetch(request: request, in: context).map(\.id) == ["i3"])
            #expect(try TestItem.count(request: request, in: context) == 2)
            #expect(try TestItem.exists(request: request.filtered(by: .order(1)), in: context) == false)
            #expect(try TestItem.fetchFirst(request: request.sorted(by: [.order]), in: context)?.id == "i2")
        }
    }

    @Test("The SQL names the table's alias and binds the values")
    func rendering() throws {
        try database.perform { context throws in
            let fragment = TestItem.Query.name(.contains("x")).fragment(in: context)
            #expect(fragment.sql == #"instr("TestItem"."a_name", ?) > 0"#)
            let relation = TestItem.Query.folder(.name("Inbox")).fragment(in: context)
            #expect(relation.sql == #""TestItem"."r_folder" IN (SELECT "testFolder_"."a_id" FROM "TestFolder" "testFolder_" WHERE "testFolder_"."a_name" = ?)"#)
            let collection = TestFolder.Query.items(.count(.greaterThan(2))).fragment(in: context)
            #expect(collection.sql == #"(SELECT COUNT(*) FROM "TestItem" "testItem_" WHERE "testItem_"."r_folder" = "TestFolder"."a_id") > ?"#)
        }
    }

    @Test("A match round-trips through Codable")
    func codable() throws {
        let match = Match<Int>.between(1, 3)
        let data = try JSONEncoder().encode(match)
        #expect(try JSONDecoder().decode(Match<Int>.self, from: data) == match)
    }
}
