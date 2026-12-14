import Foundation
import DatabaseKitGRDB

/// The schema of the bundled test model: two entities declared with the macros, so that packages
/// and apps can exercise DatabaseKitGRDB without a model of their own.
///
/// Both entities use the `a_` / `r_` storage prefixes, the way a prefixed model would; `TestItem`
/// names two columns explicitly (`kindRaw`, `positionRaw`).
///
public enum TestSchema: GRDBSchema {
    public static let entities: [DatabaseEntity.Type] = [TestFolder.self, TestItem.self]
}

//-------------------
// MARK: TestItem
//-------------------

/// A test entity with prefixed attribute names, two of them given explicitly.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
public final class TestItem: DatabaseEntity, IdentifiableDatabaseObject {

    public typealias Schema = TestSchema

    @Attribute public var id: String

    /// The name.
    @Attribute(access: .readWrite) public var name: String

    /// The position in the list, stored in another width.
    @Attribute(storeAs: Int32.self, access: .readWrite) public var order: Int

    /// A score.
    @Attribute(access: .readWrite) public var score: Double

    /// Whether the item is done.
    @Attribute(access: .readWrite) public var isDone: Bool

    /// When the item was created.
    @Attribute(access: .readWrite) public var createdAt: Date

    /// A note, optional.
    @Attribute(access: .readWrite) public var note: String?

    /// A stored enum, decoded from its raw value.
    @Attribute("kindRaw", default: Kind.plain, access: .readWrite) public var kind: Kind

    /// A position encoded as text.
    @Attribute("positionRaw", access: .readWrite) public var position: Position?

    /// Labels, stored as JSON.
    @Attribute(access: .readWrite) public var labels: [String]

    /// The folder the item is in.
    @Relationship(access: .readWrite) public var folder: TestFolder?

    /// How many times `didUpdate()` ran, for the tests of `update(with:)`.
    public private(set) var didUpdateCount = 0

    public func didUpdate() {
        didUpdateCount += 1
    }

    /// How many times `didCreate()` ran, for the tests of `create(id:)` and `fetchOrCreate(id:)`.
    public private(set) var didCreateCount = 0

    /// The identifier `didCreate()` saw, set before it runs.
    public private(set) var idSeenByDidCreate: String?

    public func didCreate() {
        didCreateCount += 1
        idSeenByDidCreate = id
    }

    /// A stored enum.
    public enum Kind: String, CaseIterable, Sendable {
        case plain, urgent, archived
    }
}

extension TestItem {
    /// A bar-beat position stored as `"bar-beat"`, the shape of a `StorageConvertible` composite.
    public struct Position: StorageConvertible, Hashable, Sendable {
        public var bar: Int
        public var beat: Int

        public init(bar: Int, beat: Int) {
            self.bar = bar
            self.beat = beat
        }

        public var storage: String { "\(bar)-\(beat)" }

        public static func decoded(from storage: String) -> Position? {
            let parts = storage.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            return Position(bar: parts[0], beat: parts[1])
        }
    }
}

extension TestItem: Comparable {
    public static func < (lhs: TestItem, rhs: TestItem) -> Bool {
        lhs.order < rhs.order
    }
}

//-------------------
// MARK: TestFolder
//-------------------

/// A test entity with `a_` / `r_` storage prefixes and `a_id` as identifier.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
public final class TestFolder: DatabaseEntity, IdentifiableDatabaseObject {

    public typealias Schema = TestSchema

    @Attribute public var id: String

    /// The folder name.
    @Attribute(access: .readWrite) public var name: String

    /// The items of the folder, by their `folder` relationship, in their order.
    @Relationship(.sorted, inverse: \TestItem.folder) public var items: [TestItem]

    /// The same items, ordered by the engine: the highest order first. The sorts of `orderedBy:`
    /// are built with `Sort(key:ascending:)`: the members `@Entity` generates aren't visible in a
    /// macro's arguments.
    @Relationship("r_itemsDescending", inverse: \TestItem.folder, orderedBy: [TestItem.Sort(key: "a_order", ascending: false)]) public var itemsDescending: [TestItem]
}
