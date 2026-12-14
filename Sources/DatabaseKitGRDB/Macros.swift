import Foundation

/// Generates the storage, the typed queries, sorts and fields of an entity, and the members the
/// context's graph calls, from its `@Attribute` and `@Relationship` declarations.
///
/// Adds to the class:
/// - `struct Record: EntityRecord`, the columns the class declares (its parent's live in the
///   parent's), read from a row and written to one, each at its default (`default:`, or the
///   type's `columnDefault`);
/// - the `record` property (`<name>Record` on a sub-entity), the initializers and the storage
///   hooks of `DatabaseEntity`;
/// - `tableName` (`table:` or the class name), `idKey` (the `id` attribute's column), the
///   hierarchy's `typeColumn`, `typeValue` and `parentEntityType`, the schema's definitions;
/// - one static `ToManyRelation` per to-many relationship (`tagsRelation`), from its `inverse:`
///   or `join:`;
/// - `struct Query: DatabaseQuery` with two static functions per attribute (`.name(Match<String>)`,
///   `.name("x")`), two per to-one relationship taking a nullability match or the target's query
///   (`.folder(.name("x"))`), one per to-many relationship taking a `CollectionMatch`;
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
///   object: `note.stored.kind` is the raw `String`, `note.stored.cue` the identifier the column holds;
/// - `class Faker: EntityFaker` with one chainable method per `Assignment` member, taking its
///   value as an autoclosure, for `FakeProviding`: `Faker().order(3).folder(try Folder.fake(in: context))`;
///   a sub-entity's inheriting its parent's; and on a final entity `typealias FakeAssignment`, its
///   own `Assignment`;
/// - one static `Field` per attribute and to-one relationship, for the expression form of the
///   queries: `Note.score > 2 && Note.name == "x"`.
///
/// A nested `Record`, `Query`, `Sort`, `AttributeAssignment`, `Assignment`, `Columns` or `Faker`
/// the class declares itself is kept.
///
/// - Parameter attributePrefix: The prefix of the attribute columns, `"a_"` for `a_text`. Empty by
///   default: the column is then named after the property (the storage lives in the record, no
///   clash with the accessor).
/// - Parameter relationshipPrefix: The prefix of the relationship columns, `"r_"` for `r_folder`.
/// - Parameter generatesAccessors: Kept for the code written against AmphoraKit; every accessor
///   comes from `@Attribute` and `@Relationship` here.
/// - Parameter storageAccess: The access of the generated record. `.private` keeps `record` inside
///   the class body: the compiler then rejects any other use, reads going through the accessors
///   and `stored`, writes through `update(with:)`.
/// - Parameter parent: The parent entity of a sub-entity, `Asset.self` for `class Lens: Asset`:
///   it must be the superclass, first in the inheritance clause. Without it, the entity is the root
///   of its hierarchy, whatever its superclass — `DatabaseEntity` or a plain base class.
/// - Parameter table: The table name, the class name by default; a sub-entity's is its parent's.
/// - Parameter typeColumn: On the root of a hierarchy, the column telling the entities of the
///   table apart (every sub-entity's rows share the root's table): `"kind"`.
/// - Parameter typeValue: The value of the type column for the entity's rows, the class name by
///   default.
/// - Parameter abstract: Whether the entity is abstract: only its sub-entities have objects.
///
/// Entity hierarchies: a non-final entity gets classes instead of structs, and a sub-entity gets
/// classes inheriting from its parent's. A sub-entity's `Query` thus has its parent's members too:
/// `GearItem.Query.brand(_:)` beside the inherited `Asset.Query.name(_:)`.
///
@attached(member, names: named(Record), named(record), named(Query), named(Sort), named(AttributeAssignment), named(Assignment), named(Columns), named(StoredValues), named(stored), named(Faker), named(FakeAssignment), named(init(row:graph:)), named(init(graph:)), named(encodeStorage(into:)), named(hasStorageChanges), named(didSaveStorage()), named(storageValue(forKey:)), named(setStorageValue(_:forKey:)), named(tableName), named(idKey), named(typeColumn), named(typeValue), named(parentEntityType), named(isAbstract), named(ownColumnDefinitions), named(joinTableDefinitions), arbitrary)
public macro Entity(attributePrefix: String = "", relationshipPrefix: String = "", generatesAccessors: Bool = true, storageAccess: StorageAccess = .internal, parent: DatabaseEntity.Type? = nil, table: String? = nil, typeColumn: String? = nil, typeValue: String? = nil, abstract: Bool = false) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "EntityMacro")

/// Leaves a column out of what `@Entity` generates, kept for the code written against AmphoraKit:
/// every column comes from `@Attribute` here, so there is nothing to leave out.
@attached(peer)
public macro StorageOnly() = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "StorageOnlyMacro")

/// Exposes a column of the class's record under a domain name and type.
///
/// ```swift
/// @Stored(\Note.Record.a_pinned) var isPinned: Bool
/// @Stored(\Note.Record.a_kind, default: Kind.note) var kind: Kind       // Kind: RawRepresentable or StorageConvertible
/// ```
///
/// The key path names the column as the record holds it: only its last component matters. The
/// property becomes computed, reading `record.a_kind`. Its type decides the conversion:
/// identical to the storage, a `RawRepresentable` or `StorageConvertible` decoded from it
/// (optional, or with a `default`). For a hand-written `Record`; `@Attribute` declares the column
/// and its accessor at once.
///
@attached(accessor)
public macro Stored<Root, Value>(_ keyPath: KeyPath<Root, Value>, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "StoredMacro")

/// Exposes a column under a domain name and type, with a fallback when the stored value doesn't
/// decode. See `Stored(_:access:)`.
@attached(accessor)
public macro Stored<Root, Value, Exposed>(_ keyPath: KeyPath<Root, Value>, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "StoredMacro")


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
public macro Attribute(_ name: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare: no equality member, sort or field. See
/// `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute(_ comparability: AttributeComparability, _ name: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare, with a fallback. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Exposed>(_ comparability: AttributeComparability, _ name: String? = nil, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare, stored in another type. See
/// `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored>(_ comparability: AttributeComparability, _ name: String? = nil, storeAs: Stored.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute `@Entity` doesn't compare, stored in another type, with a fallback. See
/// `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored, Exposed>(_ comparability: AttributeComparability, _ name: String? = nil, storeAs: Stored.Type, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder, which `@Entity` doesn't compare. See
/// `Attribute(_:coder:access:)`.
@attached(accessor)
public macro Attribute<Coder: StorageCoder>(_ comparability: AttributeComparability, _ name: String? = nil, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder, its column type spelled out, which `@Entity` doesn't
/// compare. See `Attribute(_:coder:access:)`.
@attached(accessor)
public macro Attribute<Stored, Coder: StorageCoder>(_ comparability: AttributeComparability, _ name: String? = nil, storeAs: Stored.Type, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro") where Coder.Stored == Stored

/// Declares an attribute with a fallback when the stored value doesn't decode, its column type
/// inferred. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Exposed>(_ name: String? = nil, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute stored in another type. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored>(_ name: String? = nil, storeAs: Stored.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute stored in another type, with a fallback when the stored value doesn't
/// decode. See `Attribute(_:access:)`.
@attached(accessor)
public macro Attribute<Stored, Exposed>(_ name: String? = nil, storeAs: Stored.Type, default: Exposed, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder: `@Attribute(coder: ScaleChainCoder.self) var
/// scales: [Scale]`, the column typed by the coder's `Stored`. The accessor, the queries and the
/// assignments go through the coder; the column gets no sort and no static field. See
/// `StorageCoder`.
@attached(accessor)
public macro Attribute<Coder: StorageCoder>(_ name: String? = nil, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro")

/// Declares an attribute encoded by a coder, its column type spelled out. See
/// `Attribute(_:coder:access:)`.
@attached(accessor)
public macro Attribute<Stored, Coder: StorageCoder>(_ name: String? = nil, storeAs: Stored.Type, coder: Coder.Type, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "AttributeMacro") where Coder.Stored == Stored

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
public macro Relationship(_ name: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-one relationship read unfiltered: `.unfiltered` removes the zombies only. See
/// `Relationship(_:access:)`.
@attached(accessor)
public macro Relationship(_ filter: RelationshipFilter, _ name: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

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
public macro Relationship<Root: DatabaseEntity & IdentifiableDatabaseObject, Value>(_ name: String? = nil, inverse: KeyPath<Root, Value>, orderedBy: [Root.Sort] = [], access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one, read in order. See
/// `Relationship(_:inverse:orderedBy:access:)`.
@attached(accessor)
public macro Relationship<Root: DatabaseEntity & IdentifiableDatabaseObject, Value>(_ order: RelationshipOrder, _ name: String? = nil, inverse: KeyPath<Root, Value>, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one, read unfiltered. See
/// `Relationship(_:inverse:orderedBy:access:)`.
@attached(accessor)
public macro Relationship<Root: DatabaseEntity & IdentifiableDatabaseObject, Value>(_ filter: RelationshipFilter, _ name: String? = nil, inverse: KeyPath<Root, Value>, orderedBy: [Root.Sort] = [], access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-many relationship by the targets' to-one, read in order and unfiltered. See
/// `Relationship(_:inverse:orderedBy:access:)`.
@attached(accessor)
public macro Relationship<Root: DatabaseEntity & IdentifiableDatabaseObject, Value>(_ order: RelationshipOrder, _ filter: RelationshipFilter, _ name: String? = nil, inverse: KeyPath<Root, Value>, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table (GRDB's own; Core Data read the model).
///
/// ```swift
/// @Relationship(join: "noteTag") var tags: [Tag]                                   // noteTag(noteId, tagId)
/// @Relationship(join: "entryDependency", ownerKey: "entryId", targetKey: "dependencyId") var dependencies: [Entry]
/// @Relationship(.sorted, join: "noteTag", access: .readWrite) var tags: [Tag]      // written in the join table
/// ```
///
/// The join table's keys are `<ownerTable>Id` and `<targetTable>Id` unless given; the schema
/// creates the table. With `access: .readWrite`, the setter replaces the owner's rows of the
/// join table.
///
@attached(accessor)
public macro Relationship(_ name: String? = nil, join: String, ownerKey: String? = nil, targetKey: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, read in order. See
/// `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ name: String? = nil, join: String, ownerKey: String? = nil, targetKey: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, read unfiltered. See
/// `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship(_ filter: RelationshipFilter, _ name: String? = nil, join: String, ownerKey: String? = nil, targetKey: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, read in order and unfiltered. See
/// `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship(_ order: RelationshipOrder, _ filter: RelationshipFilter, _ name: String? = nil, join: String, ownerKey: String? = nil, targetKey: String? = nil, access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a many-to-many relationship by a join table, its targets ordered by their columns
/// in SQL. See `Relationship(_:join:ownerKey:targetKey:access:)`.
@attached(accessor)
public macro Relationship<Target: DatabaseEntity & IdentifiableDatabaseObject>(_ name: String? = nil, join: String, ownerKey: String? = nil, targetKey: String? = nil, orderedBy: [Target.Sort], access: StoredAccess = .readonly) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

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
public macro Relationship<Root, Value>(_ name: String? = nil, through keyPath: KeyPath<Root, Value>) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")

/// Declares a to-one relationship read through a property of its target, the target read
/// unfiltered. See `Relationship(_:through:)`.
@attached(accessor)
public macro Relationship<Root, Value>(_ filter: RelationshipFilter, _ name: String? = nil, through keyPath: KeyPath<Root, Value>) = #externalMacro(module: "DatabaseKitGRDBMacrosPlugin", type: "RelationshipMacro")
