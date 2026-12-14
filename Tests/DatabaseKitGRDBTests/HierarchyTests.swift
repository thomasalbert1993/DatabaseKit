import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// An entity hierarchy in one table: the rows told apart by their type column, each wrapped in its
/// class, the sub-entities' queries carrying their ancestors' members.
struct HierarchyTests {

    let database = Database<HierarchySchema>.ephemeral()

    init() throws {
        try database.setup()
        try database.performAndSave { context throws in
            let brand = try HierarchyBrand.create(id: "b1", in: context)
            brand.name = "Zeiss"
            brand.label = "ZE"
            let other = try HierarchyBrand.create(id: "b2", in: context)
            other.name = "Cooke"
            other.label = "CK"
            for (id, mount, provider) in [("l1", "PL", "rental"), ("l2", "EF", "rental"), ("l3", "PL", "owned")] {
                let lens = try HierarchyLens.create(id: id, in: context)
                lens.name = "Lens \(id)"
                lens.mount = mount
                lens.provider = provider
                lens.brand = brand
            }
        }
    }

    @Test("A fetch on the root returns every sub-entity, each of its class; a sub-entity's fetch returns its descendants only")
    func fetchesByLevel() throws {
        try database.perform { context throws in
            let assets = try HierarchyAsset.fetch(sortedBy: [.name], in: context)
            #expect(assets.map(\.id) == ["b2", "l1", "l2", "l3", "b1"]) // Cooke, Lens l1…, Zeiss
            #expect(assets.filter { $0 is HierarchyBrand }.map(\.id) == ["b2", "b1"] && assets.filter { $0 is HierarchyLens }.count == 3)
            #expect(try HierarchyDynamicAsset.fetch(in: context).count == 3)
            #expect(try HierarchyLens.fetch(in: context).count == 3)
            #expect(try HierarchyBrand.fetch(in: context).count == 2)
            #expect(try HierarchyLens.fetchFirst(id: "b1", in: context) == nil) // another sub-entity's row
            #expect(try HierarchyAsset.fetch(id: "b1", in: context) is HierarchyBrand)
        }
    }

    @Test("A sub-entity's query has its own members and every ancestor's; the type column is written")
    func subEntityQueries() throws {
        try database.perform { context throws in
            #expect(try HierarchyLens.fetch(matching: [.mount("PL"), .provider("rental"), .name("Lens l1")], in: context).map(\.id) == ["l1"])
            #expect(try HierarchyLens.count(matching: .mount("PL"), in: context) == 2)
            #expect(try HierarchyLens.fetch(matching: .brand(.name("Zeiss")), sortedBy: [.mount, .name], in: context).map(\.id) == ["l2", "l1", "l3"])
            #expect(try HierarchyBrand.fetch(matching: .lenses(.any(HierarchyLens.Query.mount("EF"))), in: context).map(\.id) == ["b1"])
            #expect(try HierarchyLens.fetch(id: "l1", in: context).record.kind == "lens")
            #expect(try HierarchyLens.fetch(id: "l1", in: context).stored.name == "Lens l1" && (try HierarchyLens.fetch(id: "l1", in: context).stored.mount) == "PL")
        }
    }

    @Test("An entity created through a metatype of its root is of its own class, its row of its type value")
    func creationThroughRootMetatype() throws {
        try database.performAndSave { context in
            let type: HierarchyAsset.Type = HierarchyLens.self
            let created = try type.create(id: "l9", in: context)
            #expect(created is HierarchyLens)
        }
        try database.perform { context in
            let lens = try HierarchyLens.fetch(id: "l9", in: context)
            #expect(lens.name == "")
            #expect(HierarchyLens.fetchOrEmpty(matching: .id("l9"), in: context).count == 1)
        }
    }

    @Test("An abstract entity can't be created, the identifier is shared by the sub-entities")
    func abstractAndIdentifiers() throws {
        try database.performAndSave { context throws in
            #expect(throws: DatabaseError.abstractEntity("HierarchyAsset")) {
                try HierarchyAsset.create(id: "x", in: context)
            }
            #expect(throws: DatabaseError.alreadyExists(entity: "HierarchyLens", id: "b1")) {
                try HierarchyLens.create(id: "b1", in: context)
            }
            #expect(throws: DatabaseError.self) {
                try HierarchyLens.fetchOrCreate(id: "b1", in: context) // another sub-entity's
            }
            let (lens, inserted) = try HierarchyLens.fetchOrInsert(id: "l1", in: context)
            #expect(!inserted && lens.mount == "PL")
            let (asset, assetInserted) = try HierarchyAsset.fetchOrInsert(id: "l1", in: context)
            #expect(!assetInserted && asset is HierarchyLens)
        }
    }

    @Test("A sub-entity's assignments write its own columns and its ancestors'; its columns list every level")
    func assignmentsAndColumns() throws {
        try database.performAndSave { context throws in
            let lens = try HierarchyLens.fetch(id: "l1", in: context)
            lens.update(with: [.name("Renamed"), .provider("other"), .mount("LPL"), .brand(try HierarchyBrand.fetch(id: "b2", in: context))])
            #expect(lens.name == "Renamed" && lens.provider == "other" && lens.mount == "LPL" && lens.brand?.id == "b2")
            #expect(HierarchyLens.Columns.allColumns.count == 6) // id, name, deleted, provider, mount, brand
            #expect(HierarchyLens.Columns.mount.key == "a_mount" && HierarchyLens.Columns.name.key == "a_name")
            #expect(HierarchyLens.mount.key == "a_mount")
        }
    }

    @Test("Soft deletion by flag: the marked objects left out of the fetches, found by identifier and when asked; relationships filter them")
    func softDeletionByFlag() throws {
        try database.performAndSave { context throws in
            let lens = try HierarchyLens.fetch(id: "l1", in: context)
            lens.deleted = true
            #expect(lens.isSoftDeleted && lens.nilIfSoftDeleted == nil)
            #expect(try HierarchyLens.fetch(in: context).map(\.id) == ["l2", "l3"])
            #expect(try HierarchyLens.fetch(matching: HierarchyLens.Query.all.withDeleted(), in: context).count == 3)
            #expect(try HierarchyLens.fetch(matching: .deleted(true), in: context).map(\.id) == ["l1"])
            #expect(try HierarchyLens.fetch(id: "l1", in: context).id == "l1")
            #expect(try HierarchyAsset.count(in: context) == 4)
            let brand = try HierarchyBrand.fetch(id: "b1", in: context)
            #expect(brand.lenses.map(\.id) == ["l2", "l3"])
            try HierarchyLens.deleteAll(matching: .deleted(true), in: context)
            #expect(try HierarchyLens.count(matching: HierarchyLens.Query.all.withDeleted(), in: context) == 2)
        }
    }

    @Test("Soft deletion by date: the deletion date read, the purge by date")
    func softDeletionByDate() throws {
        let cutoff = Date(timeIntervalSince1970: 1_800_000_000)
        try database.performAndSave { context throws in
            let old = try HierarchyMemo.create(id: "m1", in: context)
            old.deletedAt = cutoff.addingTimeInterval(-100)
            let recent = try HierarchyMemo.create(id: "m2", in: context)
            recent.deletedAt = cutoff.addingTimeInterval(100)
            try HierarchyMemo.create(id: "m3", in: context)
            #expect(try HierarchyMemo.fetch(in: context).map(\.id) == ["m3"])
            #expect(old.softDeletionDate == cutoff.addingTimeInterval(-100))
            #expect(try HierarchyMemo.fetch(matching: .deleted(.lessThan(cutoff)), in: context).map(\.id) == ["m1"])
            #expect(try HierarchyMemo.count(matching: .deleted(true), in: context) == 2)
        }
    }

    @Test("Relationship filtering: an unlinked target reads nil, an unlisted one is left out, unless unfiltered")
    func relationshipFiltering() throws {
        try database.performAndSave { context throws in
            let brand = try HierarchyBrand.fetch(id: "b1", in: context)
            brand.name = "unlinked"
            let lens = try HierarchyLens.fetch(id: "l1", in: context)
            #expect(lens.brand == nil && lens.stored.brand == "b1")
            lens.name = "unlisted"
            #expect(brand.lenses.map(\.id) == ["l2", "l3"])
            #expect((brand.storageValue(forKey: "r_lenses") as? [HierarchyLens])?.count == 3) // as stored: the filtered out lens too
        }
    }

    @Test("Fake objects take the given values, the faker filling the others, an ancestor's and a relation's included")
    func fakes() throws {
        try database.performAndSave { context throws in
            let lens = try HierarchyLens.fake([.mount("EF")], in: context)
            #expect(lens.mount == "EF" && lens.name == "Lens" && lens.provider == "fake" && lens.brand?.label == "fake")
            let brand = try HierarchyBrand.fake(id: "given", [.name("Given")], in: context)
            #expect(brand.id == "given" && brand.name == "Given" && brand.label == "fake")
            let withBrand = try HierarchyLens.fake([.brand(brand)], in: context)
            #expect(withBrand.brand === brand)
            #expect(try HierarchyBrand.count(in: context) == 4) // two seeded, the first fake's, the given one: no brand faked for `withBrand`
            let many = try HierarchyLens.fakes(count: 3, in: context) { index in [.mount("M\(index)")] }
            #expect(many.map(\.mount) == ["M0", "M1", "M2"])
        }
    }
}
