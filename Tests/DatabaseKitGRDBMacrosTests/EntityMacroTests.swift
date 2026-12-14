import XCTest
import DatabaseKitGRDBMacrosPlugin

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
            @Entity(attributePrefix: "a_", relationshipPrefix: "r_")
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
                @Relationship("r_position", through: \\AssetLink.asset) public var position: Position?
            }
            """,
            "PrefixedFinalEntity"
        )
    }

    func testUnprefixedEntityKeepsHandWrittenTypes() {
        assertExpansionMatchesFixture(
            """
            @Entity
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
            "UnprefixedEntity"
        )
    }

    func testHierarchy() {
        assertExpansionMatchesFixture(
            """
            @Entity(attributePrefix: "a_", relationshipPrefix: "r_", table: "asset", typeColumn: "kind", abstract: true)
            class Asset: DatabaseEntity, IdentifiableDatabaseObject, SoftDeletable {
                typealias Schema = CatalogSchema
                static var softDeletion: SoftDeletion { .flag("a_deleted") }
                @Attribute var id: String
                @Attribute var name: String
                @Attribute var deleted: Bool?
            }

            @Entity(attributePrefix: "a_", relationshipPrefix: "r_", parent: Asset.self, typeValue: "lens")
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
            @Entity(storageAccess: .private)
            final class Secret: DatabaseEntity, IdentifiableDatabaseObject {
                typealias Schema = AppSchema
                @Attribute var id: String
                @Attribute var value: Data?
            }
            """,
            "PrivateStorage"
        )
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
        @Entity
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
            @Relationship var tags: [Tag]
        }
        """), ["'@Relationship' to many needs how its targets are found: 'inverse: \\Target.owner' (their to-one) or 'join: \"table\"'"])
    }

    func testEntityNeedsAnIdentifier() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var text: String
        }
        """), ["'@Entity' needs an 'id' attribute, the row's primary key: '@Attribute var id: String'"])
    }

    func testParentMustBeTheSuperclass() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity(parent: Asset.self)
        final class Lens: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
        }
        """), ["'parent:' must name the superclass, first in the inheritance clause: 'DatabaseEntity.self'"])
    }

    func testRelationshipNeedsAnOptionalOrAnArray() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
            @Relationship var cue: Cue
        }
        """), ["'@Relationship' expects 'Target?' for a to-one relationship or '[Target]' for a to-many one"])
    }

    func testCoderAndDefaultAreExclusive() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity
        final class Note: DatabaseEntity, IdentifiableDatabaseObject {
            @Attribute var id: String
            @Attribute(default: [], coder: TagChainCoder.self) var tags: [Tag]
        }
        """), ["'@Attribute' takes a coder or a default, not both: the coder's decode decides the fallback"])
    }

    func testRejectsStruct() {
        XCTAssertEqual(diagnosticMessages(of: """
        @Entity
        struct Note {
        }
        """), ["'@Entity' can only be applied to a DatabaseEntity subclass"])
    }
}
