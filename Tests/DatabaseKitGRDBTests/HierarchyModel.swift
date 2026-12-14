import Foundation
import DatabaseKitGRDB

/// A schema with an entity hierarchy declared with `@Entity`: an abstract root, a two-level
/// branch and a sibling, every row in one table told apart by its `kind` column.
///
/// ```
/// HierarchyAsset (abstract, table "asset", kind)   a_id, a_name, a_deleted
/// ├── HierarchyDynamicAsset                        a_provider
/// │   └── HierarchyLens (final)                    a_mount, r_brand → HierarchyBrand
/// └── HierarchyBrand (final)                       a_label, lenses (inverse of r_brand)
/// HierarchyMemo                                    a_id, a_text, a_deletedAt (soft-deleted by date)
/// ```
enum HierarchySchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [HierarchyAsset.self, HierarchyDynamicAsset.self, HierarchyBrand.self, HierarchyLens.self, HierarchyMemo.self]
}

/// The abstract root: a non-final entity, its generated types are classes. Soft-deletable and
/// relationship-filtering, which its sub-entities inherit.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", table: "asset", typeColumn: "kind", abstract: true)
class HierarchyAsset: DatabaseEntity, IdentifiableDatabaseObject, SoftDeletable, RelationshipFiltering {

    typealias Schema = HierarchySchema

    static var softDeletion: SoftDeletion { .flag("a_deleted") }

    @Attribute var id: String

    /// The name.
    @Attribute(access: .readWrite) var name: String

    /// The deletion flag, optional: a nil flag reads as not deleted.
    @Attribute(access: .readWrite) var deleted: Bool?

    /// An asset named `unlinked` reads `nil` through a to-one relationship.
    var isReadThroughToOneRelationships: Bool { name != "unlinked" }

    /// An asset named `unlisted` is left out of a to-many relationship.
    var isReadThroughToManyRelationships: Bool { name != "unlisted" }
}

/// A sub-entity that has sub-entities of its own.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", parent: HierarchyAsset.self)
class HierarchyDynamicAsset: HierarchyAsset {

    /// The provider.
    @Attribute(access: .readWrite) var provider: String
}

/// A leaf, two levels down, related to an entity of the sibling branch.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", parent: HierarchyDynamicAsset.self, typeValue: "lens")
final class HierarchyLens: HierarchyDynamicAsset {

    /// The mount.
    @Attribute(access: .readWrite) var mount: String

    /// The brand.
    @Relationship(access: .readWrite) var brand: HierarchyBrand?
}

/// A sibling leaf, one level down.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", parent: HierarchyAsset.self, typeValue: "brand")
final class HierarchyBrand: HierarchyAsset {

    /// The label.
    @Attribute(access: .readWrite) var label: String

    /// The lenses of the brand.
    @Relationship(inverse: \HierarchyLens.brand) var lenses: [HierarchyLens]
}

/// An entity outside the hierarchy, soft-deleted by date.
@Entity(store: .grdb, attributePrefix: "a_")
final class HierarchyMemo: DatabaseEntity, IdentifiableDatabaseObject, SoftDeletable {

    typealias Schema = HierarchySchema

    static var softDeletion: SoftDeletion { .date("a_deletedAt") }

    @Attribute var id: String

    /// The text.
    @Attribute(access: .readWrite) var text: String

    /// When the memo was deleted.
    @Attribute(access: .readWrite) var deletedAt: Date?
}

extension HierarchyLens: FakeProviding {
    static func fakeID() -> String { "lens_" + UUID().uuidString }

    static func faker(in context: DatabaseContext<Schema>) -> Faker {
        Faker()
            .name("Lens")
            .provider("fake")
            .mount("PL")
            .brand(try HierarchyBrand.fake(in: context))
    }
}

extension HierarchyBrand: FakeProviding {
    static func fakeID() -> String { "brand_" + UUID().uuidString }

    static func faker(in context: DatabaseContext<Schema>) -> Faker {
        Faker()
            .name("Brand \(Int.random(in: 1...999))")
            .label("fake")
    }
}

extension HierarchyLens: Comparable {
    static func < (lhs: HierarchyLens, rhs: HierarchyLens) -> Bool {
        lhs.mount < rhs.mount
    }
}
