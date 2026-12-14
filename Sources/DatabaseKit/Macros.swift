import Foundation

// The declarations of the macros, served by one plugin for both engines: `@Entity(store:)` chooses
// the storage generated.

/// Generates the storage, the typed queries, sorts and fields of an entity, and the members its
/// engine calls, from its `@Attribute` and `@Relationship` declarations.
///
/// The storage depends on the engine, chosen by `store:`:
/// - `.coreData`: one `@NSManaged` property per declaration, over the model;
/// - `.grdb`: `struct Record: EntityRecord`, the columns the class declares (its parent's live in
///   the parent's), read from a row and written to one, each at its default (`default:`, or the
///   type's `columnDefault`); the `record` property (`<name>Record` on a sub-entity), one property
///   per column forwarding to it (what the accessors read, named as the storage), the initializers
///   and the storage hooks of `DatabaseEntity`; `tableName` (`table:` or the class name), `idKey`
///   (the `id` attribute's column), the hierarchy's `typeColumn`, `typeValue` and
///   `parentEntityType`, the schema's definitions, `toManyRelations` and one static
///   `ToManyRelation` per to-many relationship (`tagsRelation`), from its `inverse:` or `join:`;
/// - `.automatic`, the default: both, in `#if canImport(DatabaseKitGRDB)` blocks — the engine the
///   target links. A target linking both engines names the store of each entity.
///
/// On both engines, adds to the class:
/// - `struct Query: DatabaseQuery` with two static functions per attribute (`.name(Match<String>)`,
///   `.name("x")`), three per to-one relationship taking a nullability match, the target or the
///   target's query (`.folder(.name("x"))`), one per to-many relationship taking a `CollectionMatch`;
/// - `struct Sort: DatabaseSort` with one static per attribute;
/// - `struct AttributeAssignment: EntityAttributeAssignment` with one static per attribute encoding
///   the value to its stored form, for `insert` and `update(matching:set:)`: `[.order(3)]`;
/// - `struct Assignment: EntityAssignment` with the same statics plus one per relationship, for
///   `update(with:)` on one object: `[.order(3), .folder(folder)]`;
/// - `enum Columns` with one static `Column` per attribute and relationship, typed by the storage
///   type, for the code that copies stored values as is: `Note.Columns.kind`; a class in a
///   hierarchy, a sub-entity's inheriting its parent's (`\Lens.Columns.Type.name`); a final
///   entity's lists them all, its parent's included, as `allColumns` (`ColumnListing`);
/// - `struct StoredValues` and `var stored`, the same columns read in their stored form on one
///   object: `note.stored.kind` is the raw `String`, `note.stored.cue` the relationship as the
///   engine holds it (the object, or the identifier the column holds);
/// - `class Faker: EntityFaker` with one chainable method per `Assignment` member, taking its
///   value as an autoclosure, for `FakeProviding`: `Faker().order(3).folder(try Folder.fake(in: context))`;
///   a sub-entity's inheriting its parent's; and on a final entity `typealias FakeAssignment`, its
///   own `Assignment`;
/// - one static `Field` per attribute and relationship, for the expression form of the queries:
///   `Note.score > 2 && Note.name == "x"`.
///
/// A nested `Record`, `Query`, `Sort`, `AttributeAssignment`, `Assignment`, `Columns` or `Faker`
/// the class declares itself is kept. On Core Data, storage written by hand (`@NSManaged`) is read
/// too, exposed by `@Stored` or by a read-only accessor named after it without its prefix.
///
/// - Parameter store: The engine the storage is generated for, `.automatic` by default.
/// - Parameter attributePrefix: The prefix of the attribute columns, `"a_"` for `a_text`: the
///   storage is a property of the class beside the accessor, so it can't share the property's name.
/// - Parameter relationshipPrefix: The prefix of the relationship columns, `"r_"` for `r_folder`.
/// - Parameter generatesAccessors: Whether to write the accessors of the storage written by hand
///   (Core Data). The macro only sees the class body: turn it off when the accessors live in
///   extensions, where a generated one would be a redeclaration.
/// - Parameter storageAccess: The access of the generated storage. `.private` keeps it inside the
///   class body: the compiler then rejects any other use, reads going through the accessors and
///   `stored`, writes through `update(with:)`.
/// - Parameter parent: The parent entity of a sub-entity, `Asset.self` for `class Lens: Asset`:
///   it must be the superclass, first in the inheritance clause. Without it, the entity is the root
///   of its hierarchy, whatever its superclass — the engine's base class or a plain base class.
/// - Parameter table: The table name (GRDB), the class name by default; a sub-entity's is its parent's.
/// - Parameter typeColumn: On the root of a hierarchy, the column telling the entities of the
///   table apart (GRDB: every sub-entity's rows share the root's table): `"kind"`.
/// - Parameter typeValue: The value of the type column for the entity's rows (GRDB), the class name
///   by default.
/// - Parameter abstract: Whether the entity is abstract (GRDB): only its sub-entities have objects.
///   Core Data reads it from the model.
///
/// Entity hierarchies: a non-final entity gets classes instead of structs, and a sub-entity gets
/// classes inheriting from its parent's. A sub-entity's `Query` thus has its parent's members too:
/// `GearItem.Query.brand(_:)` beside the inherited `Asset.Query.name(_:)`.
///
@attached(member, names: named(Record), named(record), named(Query), named(Sort), named(AttributeAssignment), named(Assignment), named(Columns), named(StoredValues), named(stored), named(Faker), named(FakeAssignment), named(init(row:graph:)), named(init(graph:)), named(encodeStorage(into:)), named(hasStorageChanges), named(didSaveStorage()), named(storageValue(forKey:)), named(setStorageValue(_:forKey:)), named(tableName), named(idKey), named(typeColumn), named(typeValue), named(parentEntityType), named(isAbstract), named(ownColumnDefinitions), named(joinTableDefinitions), named(toManyRelations), arbitrary)
public macro Entity(store: EntityStore = .automatic, attributePrefix: String = "", relationshipPrefix: String = "", generatesAccessors: Bool = true, storageAccess: StorageAccess = .internal, parent: AnyClass? = nil, table: String? = nil, typeColumn: String? = nil, typeValue: String? = nil, abstract: Bool = false) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "EntityMacro")

/// Leaves a storage property written by hand (`@NSManaged`, Core Data) out of what `@Entity`
/// generates: no query, no field, no sort, no accessor.
@attached(peer)
public macro StorageOnly() = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "StorageOnlyMacro")

/// Exposes a storage property under a domain name and type.
///
/// ```swift
/// @Stored(\Note.a_pinned) var isPinned: Bool
/// @Stored(\Note.a_kind, default: Kind.note) var kind: Kind       // Kind: RawRepresentable or StorageConvertible
/// ```
///
/// The key path names the storage: only its last component matters. The property becomes
/// computed, reading `a_kind` — the `@NSManaged` property of a Core Data entity, the property
/// `@Entity` forwards to the record of a GRDB one (on an entity declared `store: .grdb`, the key
/// path may name a column of a hand-written record, `\Note.Record.a_kind`, read as `record.a_kind`).
/// Its type decides the conversion: identical to the storage, a `RawRepresentable` or
/// `StorageConvertible` decoded from it (optional, or with a `default`). `@Attribute` declares the
/// storage and its accessor at once.
///
@attached(accessor)
public macro Stored<Root, Value>(_ keyPath: KeyPath<Root, Value>, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "StoredMacro")

/// Exposes a column under a domain name and type, with a fallback when the stored value doesn't
/// decode. See `Stored(_:access:)`.
@attached(accessor)
public macro Stored<Root, Value, Exposed>(_ keyPath: KeyPath<Root, Value>, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "StoredMacro")


/// Declares an attribute in one line: `@Entity` on the class writes the column in the record, the
/// property becomes its accessor.
///
/// ```swift
/// @Attribute var id: String                                            // the primary key
/// @Attribute var name: String                                          // a_name: String
/// @Attribute("a_sortOrder", storeAs: Int32.self) var order: Int          // stored in another width
/// @Attribute(default: Kind.note) var kind: Kind                         // RawRepresentable, a_kind: String
/// @Attribute var start: BarBeatPosition?                                // StorageConvertible, a_start: String?
/// @Attribute(storeAs: String?.self, default: Kind.note) var kind: Kind   // optional column, non-optional property
/// @Attribute(storeAs: Set<String>?.self) var labels: Set<String>         // optional column, empty for nil
/// @Attribute(access: .readWrite) var isPinned: Bool                      // with a setter
/// @Attribute(.opaque) var version: SemanticVersion                       // no equality, sort or field
/// ```
///
/// The column name is the property name behind the `attributePrefix` of the enclosing `@Entity`,
/// unless given. Without `storeAs:`, the column takes the property's type when SQLite stores it
/// as is, and `Type.StoredColumn` otherwise — the raw value of a `RawRepresentable`, the storage of
/// a `StorageConvertible`, or the type's own `typealias StoredColumn`. `storeAs:` stays for a
/// column whose optionality differs from the property's, an `Int` in another width, a collection
/// of converted values and a coder. A collection or a composite is stored as JSON (the record
/// is `Codable`), and gets no equality member, sort or field. The `default:` is the accessor's
/// fallback for an undecodable value, and the column's default for a new object.
///
@attached(accessor)
public macro Attribute(_ name: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare: no equality member, sort or field. See
/// `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute(_ comparability: AttributeComparability, _ name: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare, with a fallback. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Exposed>(_ comparability: AttributeComparability, _ name: String? = nil, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare, stored in another type. See
/// `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored>(_ comparability: AttributeComparability, _ name: String? = nil, storeAs: Stored.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare, stored in another type, with a fallback. See
/// `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored, Exposed>(_ comparability: AttributeComparability, _ name: String? = nil, storeAs: Stored.Type, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder, which `@Entity` doesn't compare. See
/// `Attribute(_:coder:access:)`.
@attached(accessor)
public macro Attribute<Coder: StorageCoder>(_ comparability: AttributeComparability, _ name: String? = nil, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder, its column type spelled out, which `@Entity` doesn't
/// compare. See `Attribute(_:coder:access:)`.
@attached(accessor)
public macro Attribute<Stored, Coder: StorageCoder>(_ comparability: AttributeComparability, _ name: String? = nil, storeAs: Stored.Type, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro") where Coder.Stored == Stored

/// Declares an attribute with a fallback when the stored value doesn't decode, its column type
/// inferred. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Exposed>(_ name: String? = nil, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute stored in another type. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored>(_ name: String? = nil, storeAs: Stored.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute stored in another type, with a fallback when the stored value doesn't
/// decode. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored, Exposed>(_ name: String? = nil, storeAs: Stored.Type, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder: `@Attribute(coder: ScaleChainCoder.self) var
/// scales: [Scale]`, the column typed by the coder's `Stored`. The accessor, the queries and the
/// assignments go through the coder; the column gets no sort and no static field. See
/// `StorageCoder`.
@attached(accessor)
public macro Attribute<Coder: StorageCoder>(_ name: String? = nil, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder, its column type spelled out. See
/// `Attribute(_:coder:access:)`.
@attached(accessor)
public macro Attribute<Stored, Coder: StorageCoder>(_ name: String? = nil, storeAs: Stored.Type, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "AttributeMacro") where Coder.Stored == Stored

/// Declares a to-one relationship in one line: `@Entity` on the class writes the column holding
/// the target's identifier, the property becomes its zombie-safe accessor.
///
/// ```swift
/// @Relationship var cue: Cue?                 // r_cue: Cue.ID?, nil when the cue is a zombie
/// @Relationship(.unfiltered) var all: Cue?    // the soft-deleted and filtered out cue too
/// ```
///
/// The column name is the property name behind the `relationshipPrefix` of the enclosing
/// `@Entity`, unless given. Besides the zombies, the accessor leaves out a soft-deleted object of
/// a `SoftDeletable` target and an object a `RelationshipFiltering` target filters out, unless
/// declared `.unfiltered`. A to-many relationship names how its targets are found:
/// `Relationship(inverse:)` or `Relationship(join:)`.
///
@attached(accessor)
public macro Relationship(_ name: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-one relationship read unfiltered: `.unfiltered` removes the zombies only. See
/// `Relationship(_:access:)`.
@attached(accessor)
public macro Relationship(_ filter: RelationshipFilter, _ name: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship read in the target's order (`.sorted`, its `Comparable`
/// conformance), the targets found by the model (Core Data). See `Relationship(_:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ name: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship read in the target's order and unfiltered, the targets found
/// by the model (Core Data). See `Relationship(_:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ filter: RelationshipFilter, _ name: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one: their column holding the owner's
/// identifier (GRDB's own; Core Data read the model).
///
/// ```swift
/// @Relationship(inverse: \Tag.note) var tags: [Tag]                              // tag.r_note = note.id
/// @Relationship(.sorted, inverse: \Tag.note) var tags: [Tag]                     // by Tag's Comparable conformance
/// @Relationship(inverse: \Event.project, orderedBy: [.date.descending]) var events: [Event]
/// @Relationship(.unfiltered, inverse: \Entry.project) var allEntries: [Entry]    // the soft-deleted too
/// ```
///
/// The key path names the targets' to-one relationship property (`\Tag.note`), whose column the
/// relationship reads. `orderedBy:` sorts the targets by their columns in SQL; `.sorted` by the
/// target's `Comparable` conformance in memory. With `access: .readWrite`, the setter writes the
/// targets' column.
///
@attached(accessor)
public macro Relationship<Root: IdentifiableDatabaseObject, Value>(_ name: String? = nil, inverse: KeyPath<Root, Value>, orderedBy: [Root.Sort] = [], deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one, read in order. See
/// `Relationship(_:inverse:orderedBy:access:)`.
@attached(accessor)
public macro Relationship<Root: IdentifiableDatabaseObject, Value>(_ order: RelationshipOrder, _ name: String? = nil, inverse: KeyPath<Root, Value>, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one, read unfiltered. See
/// `Relationship(_:inverse:orderedBy:access:)`.
@attached(accessor)
public macro Relationship<Root: IdentifiableDatabaseObject, Value>(_ filter: RelationshipFilter, _ name: String? = nil, inverse: KeyPath<Root, Value>, orderedBy: [Root.Sort] = [], deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one, read in order and unfiltered. See
/// `Relationship(_:inverse:orderedBy:access:)`.
@attached(accessor)
public macro Relationship<Root: IdentifiableDatabaseObject, Value>(_ order: RelationshipOrder, _ filter: RelationshipFilter, _ name: String? = nil, inverse: KeyPath<Root, Value>, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the storage key of the targets' relationship back, named
/// (GRDB's own; Core Data reads the model).
///
/// ```swift
/// @Relationship(inverseKey: "r_parent") var children: [Category]                   // category.r_parent = category.id
/// @Relationship(inverseKey: "r_tags") var notes: [Note]                            // the join table of Note.tags, its keys swapped
/// ```
///
/// The key names the targets' to-one (their column holding the owner's identifier) or their
/// many-to-many (its join table read the other way). Checked when the database is set up: an
/// unknown key fails `setup()`. A key path (`inverse: \Tag.note`) checks at compile time instead,
/// but a key path into a class whose expansion needs this one — every pair of a to-many and its
/// to-one back — is a circular reference for the compiler.
///
/// On a to-one, the key names the target's to-one back: a one-to-one, both columns kept in step on
/// GRDB as Core Data keeps its inverses (setting one side sets the other, detaching the former
/// partners).
///
/// ```swift
/// @Relationship(inverseKey: "r_next", access: .readWrite) var previous: Step?     // previous.r_next = self
/// ```
///
@attached(accessor)
public macro Relationship(_ name: String? = nil, inverseKey: String, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the column of the targets' to-one, read in order. See
/// `Relationship(_:inverseKey:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ name: String? = nil, inverseKey: String, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the column of the targets' to-one, read unfiltered. See
/// `Relationship(_:inverseKey:access:)`.
@attached(accessor)
public macro Relationship(_ filter: RelationshipFilter, _ name: String? = nil, inverseKey: String, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the column of the targets' to-one, read in order and
/// unfiltered. See `Relationship(_:inverseKey:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ filter: RelationshipFilter, _ name: String? = nil, inverseKey: String, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// What deleting the owner of a relationship does to its targets (`@Relationship(deleteRule:)`).
///
/// GRDB's own: the generated `cascadeDeletion()` deletes the targets of the `.cascade`
/// relationships with their owner. Core Data reads the model's delete rules and ignores it.
public enum DeleteRule: Sendable {

    /// The targets stay; their relationship back is emptied (the foreign key is set to `NULL`, the
    /// join table's rows go).
    case nullify

    /// The targets are deleted with their owner.
    case cascade
}

/// The join table of a many-to-many relationship (`@Relationship(join:)`).
public enum JoinTable: Sendable, ExpressibleByStringLiteral {

    /// A table named by the declaration.
    case named(String)

    /// The table named after the entity and the property: `Note_tags` for `Note.tags`.
    case derived

    public init(stringLiteral value: String) {
        self = .named(value)
    }
}

/// Declares a many-to-many relationship by a join table (GRDB's own; Core Data read the model).
///
/// ```swift
/// @Relationship(join: .derived) var tags: [Tag]                                    // Note_tags(noteId, tagId)
/// @Relationship(join: "noteTag") var tags: [Tag]                                   // noteTag(noteId, tagId)
/// @Relationship(join: "entryDependency", ownerKey: "entryId", targetKey: "dependencyId") var dependencies: [Entry]
/// @Relationship(.sorted, join: .derived, access: .readWrite) var tags: [Tag]       // written in the join table
/// ```
///
/// The join table's keys are `<ownerTable>Id` and `<targetTable>Id` unless given — `ownerId` and
/// `targetId` when the targets are of the owner's entity; the schema creates the table. With
/// `access: .readWrite`, the setter replaces the owner's rows of the join table. The other side
/// of the relationship reflects it: `@Relationship(inverseKey: "r_tags") var notes: [Note]` on
/// `Tag` reads the same table, its keys swapped.
///
@attached(accessor)
public macro Relationship(_ name: String? = nil, join: JoinTable, ownerKey: String? = nil, targetKey: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, read in order. See
/// `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ name: String? = nil, join: JoinTable, ownerKey: String? = nil, targetKey: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, read unfiltered. See
/// `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship(_ filter: RelationshipFilter, _ name: String? = nil, join: JoinTable, ownerKey: String? = nil, targetKey: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, read in order and unfiltered. See
/// `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ filter: RelationshipFilter, _ name: String? = nil, join: JoinTable, ownerKey: String? = nil, targetKey: String? = nil, deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, its targets ordered by their columns
/// in SQL. See `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship<Target: IdentifiableDatabaseObject>(_ name: String? = nil, join: JoinTable, ownerKey: String? = nil, targetKey: String? = nil, orderedBy: [Target.Sort], deleteRule: DeleteRule = .nullify, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-one relationship read through a property of its target: the column holds the key
/// path's root, the property exposes what the root's property holds, cast to its type.
///
/// ```swift
/// @Relationship("r_position", through: \AssetLink.asset) var position: CrewPosition?  // r_position: AssetLink.ID?
/// ```
///
/// The target is read like any relationship's — zombies, soft-deleted and filtered out objects
/// removed — before its property is; a value that isn't of the exposed type reads `nil`. `@Entity`
/// types the queries, assignments and columns by the root: `.position(.id("x"))`, and
/// `stored.position` is the link's identifier. Read-only: writes go through `update(with:)`.
///
@attached(accessor)
public macro Relationship<Root, Value>(_ name: String? = nil, through keyPath: KeyPath<Root, Value>) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-one relationship read through a property of its target, the target read
/// unfiltered. See `Relationship(_:through:)`.
@attached(accessor)
public macro Relationship<Root, Value>(_ filter: RelationshipFilter, _ name: String? = nil, through keyPath: KeyPath<Root, Value>) = #externalMacro(module: "DatabaseKitMacrosPlugin", type: "RelationshipMacro")
