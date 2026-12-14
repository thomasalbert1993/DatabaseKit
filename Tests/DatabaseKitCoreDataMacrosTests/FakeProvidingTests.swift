import CoreData
import Testing
import DatabaseKitCoreData
import DatabaseKitCoreDataTestSupport

/// Objects inserted with the values a test gives, the others filled by the entity, on the
/// hierarchy model: sub-entities conform with their own columns and assignments.
@Suite("Fake objects")
@MainActor
struct FakeProvidingTests {

    private func makeDatabase() throws -> Database<HierarchySchema> {
        let database = Database<HierarchySchema>.ephemeral(name: "Fakes")
        try database.setup()
        return database
    }

    @Test("a final sub-entity lists its columns and every ancestor's, from the root")
    func allColumnsIncludeTheAncestors() {
        #expect(HierarchyLens.Columns.allColumns.count == 6)
        #expect(HierarchyLens.Columns.allColumns.contains(\.name))
        #expect(HierarchyLens.Columns.allColumns.contains(\.provider))
        #expect(HierarchyLens.Columns.allColumns.last == \.brand)
        #expect(HierarchyMemo.Columns.allColumns == [\.id, \.text, \.deletedAt])
    }

    @Test("a sub-entity's faker takes its ancestors' columns, the chain staying the sub-entity's")
    func fakerInheritsTheAncestors() {
        let faker: HierarchyLens.Faker = HierarchyLens.Faker().name("Supreme").mount("PL").provider("rental")
        #expect(faker.valueProviders.map(\.storageKey) == ["a_name", "a_mount", "a_provider"])
    }

    @Test("a column set twice keeps its last value, at its first place")
    func fakerReplacesAValue() throws {
        let faker = HierarchyMemo.Faker().text("first").deletedAt(nil).text("second")
        #expect(faker.valueProviders.map(\.storageKey) == ["a_text", "a_deletedAt"])
        #expect(try faker.valueProviders[0].value() as? String == "second")
    }

    @Test("the columns left out get their fake value, an ancestor's and a relation's included")
    func missingColumnsAreFilled() throws {
        let database = try makeDatabase()
        let lens = try HierarchyLens.fake(in: database.viewContext)
        #expect(lens.id.hasPrefix("lens-"))
        #expect(lens.a_name == "Fake lens")
        #expect(lens.a_provider == "rental")
        #expect(lens.a_mount == "PL")
        #expect(lens.r_brand?.a_label == "FAKE")
        #expect(try HierarchyBrand.count(in: database.viewContext) == 1)
    }

    @Test("the given values win, and a given relation isn't faked")
    func givenValuesAreKept() throws {
        let database = try makeDatabase()
        let brand = try HierarchyBrand.fake([.label("ZEISS")], in: database.viewContext)
        let lens = try HierarchyLens.fake(id: "lens-1", [.name("Supreme"), .mount("LPL"), .brand(brand)], in: database.viewContext)
        #expect(lens.id == "lens-1")
        #expect(lens.a_name == "Supreme")
        #expect(lens.a_mount == "LPL")
        #expect(lens.r_brand === brand)
        #expect(try HierarchyBrand.count(in: database.viewContext) == 1)
    }

    @Test("a column without a fake value keeps the model's default")
    func columnWithoutFakeValue() throws {
        let database = try makeDatabase()
        let memo = try HierarchyMemo.fake(in: database.viewContext)
        #expect(memo.a_text == "")
        #expect(memo.a_deletedAt == nil)
    }

    @Test("fakes(count:) inserts one object per index, with its assignments")
    func fakesByIndex() throws {
        let database = try makeDatabase()
        let memos = try HierarchyMemo.fakes(count: 3, in: database.viewContext) { index in
            [.text("memo \(index)")]
        }
        #expect(memos.map(\.a_text) == ["memo 0", "memo 1", "memo 2"])
        #expect(Set(memos.map(\.id)).count == 3)
        #expect(try database.viewContext.nsContext.count(for: NSFetchRequest(entityName: "HierarchyMemo")) == 3)
    }
}

extension HierarchyLens: FakeProviding {

    static func fakeID() -> String {
        "lens-\(UUID().uuidString)"
    }

    static func faker(in context: DatabaseContext<HierarchySchema>) -> Faker {
        Faker()
            .name("Fake lens")
            .provider("rental")
            .mount("PL")
            .brand(try HierarchyBrand.fake(in: context))
    }
}

extension HierarchyBrand: FakeProviding {

    static func fakeID() -> String {
        "brand-\(UUID().uuidString)"
    }

    static func faker(in context: DatabaseContext<HierarchySchema>) -> Faker {
        Faker()
            .name("Fake brand")
            .label("FAKE")
    }
}

extension HierarchyMemo: FakeProviding {

    static func fakeID() -> String {
        "memo-\(UUID().uuidString)"
    }

    static func faker(in context: DatabaseContext<HierarchySchema>) -> Faker {
        Faker()
    }
}
