// One entity file for both engines: the host decides which engine it links, the file follows.
// `@Entity` without `store:` expands for both in `#if canImport(DatabaseKitGRDB)` blocks; the
// imports pick the engine the same way. A target linking both engines names the store instead.
#if canImport(DatabaseKitGRDB)
import DatabaseKitGRDB
#else
import DatabaseKitCoreData
#endif

/// A note and its tags, declared once, stored by Core Data or by GRDB.
@Entity(attributePrefix: "a_", relationshipPrefix: "r_")
public final class PortableNote: EntityBase, IdentifiableDatabaseObject {

    public typealias Schema = PortableSchema

    @Attribute public var id: String

    /// The text.
    @Attribute(access: .readWrite) public var text: String

    /// Whether the note is pinned.
    @Attribute(access: .readWrite) public var isPinned: Bool

    /// The tags, found by their `note` on GRDB, by the model on Core Data.
    @Relationship(.sorted, inverse: \PortableTag.note) public var tags: [PortableTag]
}

/// A tag of a note.
@Entity(attributePrefix: "a_", relationshipPrefix: "r_")
public final class PortableTag: EntityBase, IdentifiableDatabaseObject {

    public typealias Schema = PortableSchema

    @Attribute public var id: String

    /// The name.
    @Attribute(access: .readWrite) public var name: String

    /// The note the tag belongs to.
    @Relationship(access: .readWrite) public var note: PortableNote?
}

// A conformance whose requirement is an operator is declared in an extension: the compiler
// resolves it twice when the class body holds the `#if` blocks `@Entity` expands to.
extension PortableTag: Comparable {
    public static func < (lhs: PortableTag, rhs: PortableTag) -> Bool {
        lhs.name < rhs.name
    }
}

/// What a host does with the entities, the same on both engines.
public enum PortableQueries {

    /// The pinned notes, by text.
    public static var pinned: Request<PortableNote> {
        Request(matching: .isPinned(true), sortedBy: [.text])
    }

    /// The notes tagged with a name starting with the prefix.
    public static func tagged(_ prefix: String) -> PortableNote.Query {
        .tags(.any(.name(.hasPrefix(prefix))))
    }
}
