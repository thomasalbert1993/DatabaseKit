import XCTest
import DatabaseKitMacrosPlugin

/// The code `@Entity`, `@Attribute` and `@Relationship` generate — the record, the storage hooks,
/// the statics, the typed members and the accessors — checked against recorded fixtures, and the
/// diagnostics of the declarations the macros refuse.
final class EntityMacroTests: XCTestCase {

    //-------------------
    // MARK: Expansions
    //-------------------

    func testPrefixedFinalEntity() {
        assertExpansionMatchesFixture(
            """
            @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
            public final class Note: DatabaseEntity, IdentifiableDatabaseObject {
                public typealias Schema = AppSchema
                @Attribute public var id: String
                /// The text.
                @Attribute(access: .readWrite) public var text: String
                @Attribute("a_sortOrder", storeAs: Int32.self) public var order: Int
                @Attribute(default: Kind.note) public var kind: Kind
                @Attribute public var start: BarBeatPosition?
                @Attribute(storeAs: Set<String>?.self) public var labels: Set<String>
                @Attribute(.opaque) public var version: SemanticVersion
                @Attribute(coder: TagChainCoder.self) public var chain: [Tag]
                @Relationship(access: .readWrite) public var cue: Cue?
                @Relationship(.sorted, inverse: \\Tag.note) public var tags: [Tag]
                @Relationship(join: "noteLink", ownerKey: "noteId", targetKey: "linkId", access: .readWrite) public var links: [Link]
                @Relationship(inverse: \\Event.note, orderedBy: [.date.descending]) public var events: [Event]
                @Relationship("r_position", through: \\AssetLink.asset) public var position: Position?
            }
            """,
            "PrefixedFinalEntity"
        )
    }

    func testPrefixedEntityKeepsHandWrittenTypes() {
        assertExpansionMatchesFixture(
            """
            @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
            final class Item: DatabaseEntity, IdentifiableDatabaseObject {
                typealias Schema = AppSchema
                static var idKey: String { "key" }
                @Attribute("key") var id: String
                @Attribute var name: String
                struct Query: DatabaseKitGRDB.DatabaseQuery {
                    let expression: DatabaseKitGRDB.QueryExpression<Item>
                    init(_ expression: DatabaseKitGRDB.QueryExpression<Item>) { self.expression = expression }
                }
                var stored: Int { 0 }
            }
            """,
            "HandWrittenTypes"
        )
    }

    func testHierarchy() {
        assertExpansionMatchesFixture(
            """
            @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", table: "asset", typeColumn: "kind", abstract: true)
            class Asset: DatabaseEntity, IdentifiableDatabaseObject, SoftDeletable {
                typealias Schema = CatalogSchema
                static var softDeletion: SoftDeletion { .flag("a_deleted") }
                @Attribute var id: String
                @Attribute var name: String
                @Attribute var deleted: Bool?
            }

            @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", parent: Asset.self, typeValue: "lens")
            final class Lens: Asset {
                @Attribute var mount: String
                @Relationship var brand: Brand?
            }
            """,
            "Hierarchy"
        )
    }

    func testPrivateStorage() {
        assertExpansionMatchesFixture(
            """
            @Entity(store: .grdb, attributePrefix: "a_", storageAccess: .private)
            final class Secret: DatabaseEntity, IdentifiableDatabaseObject {
                typealias Schema = AppSchema
                @Attribute var id: String
                @Attribute var value: Data?
            }
            """,
            "PrivateStorage"
        )
    }

    func testAutomaticStoreEmitsBothEnginesTheCommonMembersOnce() {
        assertExpansionMatchesFixture(
            """
            @Entity(attributePrefix: "a_", relationshipPrefix: "r_")
            final class Note: EntityBase, IdentifiableDatabaseObject {
                typealias Schema = AppSchema
                @Attribute var id: String
                @Attribute(access: .readWrite) var text: String
                @Relationship var cue: Cue?
                @Relationship(inverse: \\Tag.note) var tags: [Tag]
            }
            """,
            "Automatic"
        )
        let (expanded, diagnostics) = expand(
            """
            @Entity(attributePrefix: "a_", relationshipPrefix: "r_")
            final class Note: EntityBase, IdentifiableDatabaseObject {
                typealias Schema = AppSchema
                @Attribute var id: String
                @Attribute(access: .readWrite) var text: String
            }
            """
        )
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")
        XCTAssertEqual(expanded.components(separatedBy: "#if canImport(DatabaseKitGRDB)").count - 1, 2, "the storage and the stored values differ, the rest reads the same")
        XCTAssertEqual(expanded.components(separatedBy: "struct Query: DatabaseKit.DatabaseQuery").count - 1, 1, "the query is generated once")
        XCTAssertTrue(expanded.contains("@NSManaged var a_text: String") && expanded.contains("struct Record: DatabaseKitGRDB.EntityRecord"))
    }

    func testCoreDataStoreIgnoresTheGRDBArguments() {
        let (expanded, diagnostics) = expand(
            """
            @Entity(store: .coreData, attributePrefix: "a_", relationshipPrefix: "r_", table: "note", typeColumn: "kind", abstract: true)
            final class Note: NSManagedObject, IdentifiableDatabaseObject {
                typealias Schema = AppSchema
                @Attribute var id: String
                @Relationship(inverse: \\Tag.note) var tags: [Tag]
                @Relationship(join: "noteLink", access: .readWrite) var links: [Link]
            }
            """
        )
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")
        XCTAssertFalse(expanded.contains("DatabaseKitGRDB"), expanded)
        XCTAssertTrue(expanded.contains("@NSManaged var r_tags: Set<Tag>") && expanded.contains("@NSManaged var r_links: Set<Link>"))
    }

    //-------------------
    // MARK: Diagnostics
    //-------------------

    func testAttributeOutsideAnEntityIsRejected() {
        XCTAssertEqual(diagnosticMessages(of: """
        final class Note {
            @Attribute var text: String
        }
        """), ["'@Attribute' requires '@Entity' on the enclosing class, which declares the storage"])
    }

    func testToManyNeedsInverseOrJoin() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
            @Relationship var tags: [Tag]
        }
        """), ["'@Relationship' to many needs how its targets are found: 'inverse: \\Target.owner' (their to-one) or 'join: \"table\"'"])
    }

    func testEntityNeedsAnIdentifier() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var text: String
        }
        """), ["'@Entity' needs an 'id' attribute, the row's primary key: '@Attribute var id: String'"])
    }

    func testParentMustBeTheSuperclass() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(store: .grdb, attributePrefix: "a_", parent: Asset.self)
        final class Lens: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
        }
        """), ["'parent:' must name the superclass, first in the inheritance clause: 'DatabaseEntity.self'"])
    }

    func testRelationshipNeedsAnOptionalOrAnArray() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
            @Relationship var cue: Cue
        }
        """), ["'@Relationship' expects 'Target?' for a to-one relationship or '[Target]' for a to-many one"])
    }

    func testCoderAndDefaultAreExclusive() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
            @Attribute(default: [], coder: TagChainCoder.self) var tags: [Tag]
        }
        """), ["'@Attribute' takes a coder or a default, not both: the coder's decode decides the fallback"])
    }

    func testRejectsStruct() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
        struct Note {
        }
        """), ["'@Entity' can only be applied to a DatabaseEntity subclass"])
    }
}
