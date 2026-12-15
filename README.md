# DatabaseKit

A small, strict persistence layer for Swift 6 with two engines under one surface: **Core Data**
on Apple platforms, **GRDB** (SQLite) everywhere Swift runs — iOS, macOS, Linux, Android. One
`Database` per schema, typed contexts, typed queries that never spell a storage key at the call
site, and `@Entity` macros that declare a column in one line, for either engine.

- **Schema-typed.** `Database<Schema>` and `DatabaseContext<Schema>`: passing a context of one
  store to the entities of another is a compile error.
- **Typed queries and values.** `Note.fetch(matching: [.isPinned(true), .score(.greaterThan(2))], in: context)`,
  `Note.isPinned == true && Note.score > 2`, `Note.update(matching: .kind(.marker), set: [.order(0)], in: context)`.
  Rendered to an `NSPredicate` or to SQL, the same query tree underneath.
- **One line per column.** `@Attribute("a_sortOrder", storeAs: Int32.self) var order: Int` declares
  the storage and its typed accessor — `@NSManaged` on Core Data, a column of a generated record on
  GRDB.
- **One entity file for both engines**, when wanted: `@Entity` expands for the engine the target
  links (`Examples/Portable`).
- **Swift 6 strict concurrency.** `Sendable` for real, state under `Mutex`.

## Requirements

| Platform | Minimum |
|---|---|
| iOS | 18 |
| macOS | 15 |
| tvOS | 18 |
| watchOS | 11 |
| visionOS | 2 |
| Linux, Android | GRDB engine only, wherever GRDB builds |

Swift 6.2. GRDB 7. Xcode asks to trust the macros plugin once per revision; command-line builds
pass `-skipMacroValidation`.

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/thomasalbert1993/DatabaseKit", from: "2.0.0")
]
```

| Product | Add it to | Contents |
|---|---|---|
| `DatabaseKit` | — (comes with an engine) | The core: protocols, typed queries, conversions, the macros `@Entity`, `@Attribute`, `@Relationship`, `@Stored`, `@StorageOnly` |
| `DatabaseKitCoreData` | an Apple app | `Database` over `NSPersistentContainer`, contexts, queues, `FetchController`, batch requests; re-exports `DatabaseKit` and `CoreData` |
| `DatabaseKitGRDB` | any app | `Database` over a `DatabasePool`, an object graph per transaction, tables derived from the entities; re-exports `DatabaseKit` and `GRDB` |
| `DatabaseKitCoreDataTestSupport`, `DatabaseKitGRDBTestSupport` | test targets | ephemeral databases, `RecordingLogger`, a test model |

A file imports one engine: `import DatabaseKitCoreData` or `import DatabaseKitGRDB`. Both engines
declare `Database<Schema>` and `DatabaseContext<Schema>`.

## Core concepts

| Type | Role |
|---|---|
| `DatabaseSchema` | A marker type naming the entities of one store, refined by `CoreDataSchema` (the model) and `GRDBSchema` (the entities, the migrations). |
| `Database<Schema>` | The store, its contexts and background work, `clear()`, `exportStore(to:)`. |
| `DatabaseContext<Schema>` | A context of that schema only. `nsContext` or `db` is the escape hatch. |
| `DatabaseObject` | An entity: its `Schema`, `Query`, `Sort`, assignments, `Columns`. No identifier required. |
| `IdentifiableDatabaseObject` | An entity with an `id` stored under `idKey`: `fetch(id:)`, `create(id:)`, `.id(_:)`, `delete(ids:)`, `reference`… Every GRDB entity is one. |
| `EntityBase` | The engine's base class: `NSManagedObject` or `DatabaseEntity`. |
| `SoftDeletable` | An entity whose objects are marked deleted: typed fetches leave them out. |
| `Match<Value>` | A condition on one value: `.equal`, `.greaterThan`, `.in`, `.contains`, `.isNil`… |
| `QueryExpression`, `QueryNode` | The query tree the engines render, built by the generated `Query` members. |

## Setting up

### Core Data

```swift
import DatabaseKitCoreData

enum AppSchema: CoreDataSchema {
    nonisolated(unsafe) static let model = NSManagedObjectModel(contentsOf: Bundle.main.url(forResource: "App", withExtension: "momd")!)!
}

let database: Database<AppSchema> = {
    var configuration = DatabaseConfiguration(name: "App")      // App.sqlite in the default directory
    configuration.logger = MyLogger()                             // any DatabaseLogging, nil = silent
    configuration.didClear = { purgeCachedFiles() }               // runs on the main actor inside clear()
    return Database(configuration: configuration)
}()

let outcome = try database.setup()                               // idempotent
if outcome == .recreatedAfterLoadFailure { resetSyncState() }
```

`storage: .ephemeral` gives a store on `/dev/null`. `storeOptions` (history tracking, remote
change notifications, file protection, pragmas, `vacuum: .whenFragmented()`), `loadFailurePolicy`,
`seedStoreURL` (copied in place when the store file doesn't exist, and after every `clear()`),
`makeBackgroundContext()`, `storeDescription` and `DatabaseQueues` are the Core Data engine's own.

### GRDB

```swift
import DatabaseKitGRDB

enum AppSchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [Folder.self, Note.self, Tag.self]   // a referenced table first

    static func migrate(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1") { db in try createTables(in: db) }          // from the entities
        migrator.registerMigration("v2") { db in try db.alter(table: "Note") { $0.add(column: "a_pinned", .boolean) } }
    }
}

let database = Database<AppSchema>(configuration: DatabaseConfiguration(name: "App"))
try database.setup()
```

The first migration creates every table and join table from the entities: one column per
`@Attribute` and to-one `@Relationship`, typed by SQLite affinity, `NOT NULL` for a non-optional
column, a deferred foreign key for a relationship, an index on each foreign key, the type column of
a hierarchy. `checksForeignKeys` (on by default) runs `PRAGMA foreign_key_check` before each
commit. `seedStoreURL` and `exportStore(to:)` (`VACUUM INTO`) work as on Core Data.

## Entities

Each column is one line: `@Entity` writes the storage, the property becomes its accessor.

```swift
@Entity(store: .coreData, attributePrefix: "a_", relationshipPrefix: "r_")
final class Note: NSManagedObject, IdentifiableDatabaseObject {
    typealias Schema = AppSchema

    @Attribute var id: String                                                  // a_id: the identifier (idKey)

    /// The note text.
    @Attribute(access: .readWrite) var text: String                            // a_text: String

    /// The position in the list.
    @Attribute("a_sortOrder", storeAs: Int32.self) var order: Int               // renamed, another width

    /// What the note is.
    @Attribute(default: Kind.text) var kind: Kind                               // RawRepresentable, a_kind: String

    /// Where it starts, in bars and beats.
    @Attribute var start: BarBeatPosition?                                      // StorageConvertible, a_start: String?

    @Relationship var cue: Cue?                                                 // r_cue, nil when it is a zombie
    @Relationship(.sorted, inverse: \Tag.note) var tags: [Tag]                 // r_tags, zombies removed, sorted
}
```

- **`store:`** chooses the engine the storage is generated for: `.coreData` (`@NSManaged`
  properties over the model), `.grdb` (a `Record` struct read from a row, the members the graph
  and the schema read) or `.automatic`, the default (both, in `#if canImport(DatabaseKitGRDB)`
  blocks: the engine the target links). A target linking both engines names the store.
- The storage is a property of the class beside the accessor: it needs a prefix or an explicit
  name (`"a_sortOrder"`). `storageAccess: .private` keeps it inside the class body.
- A to-many relationship reads as `[Target]`, in no particular order unless `.sorted` (the target's
  `Comparable` conformance, in memory) or `orderedBy:` (the engine's order: in SQL on GRDB, the
  sort descriptors in memory on Core Data). Its sorts are built with `Sort(key:ascending:)`: the
  members `@Entity` generates aren't visible in a macro's arguments.
- GRDB has no model to read a to-many from: `inverse: \Tag.note` or `inverseKey: "r_note"` names
  the targets' to-one, whose column holds the owner's identifier; `join: .derived` a join table
  named after the entity and the property (`Note_tags`, its keys `noteId` and `tagId`, or `ownerId`
  and `targetId` for a reflexive one), `join: "noteTag"` one named (`ownerKey:` / `targetKey:` when
  the columns aren't `<ownerTable>Id` / `<targetTable>Id`). The other side of a many-to-many reflects
  it: `inverseKey: "r_tags"` reads the same table the other way. A key path into a class whose
  expansion needs this one is a circular reference for the compiler — every pair of a to-many and
  its to-one back — so `inverseKey:` names the storage key instead, checked when the database is set
  up. Core Data accepts and ignores them, as it does `table:`, `typeColumn:`, `typeValue:` and
  `abstract:`.
- A relationship can be read through a property of its target:
  `@Relationship("r_position", through: \Link.asset) var position: Position?`, read-only.
- Without `storeAs:`, a type the store keeps as is keeps its type, and any other names
  `Type.StoredColumn`: the raw value of a `RawRepresentable`, the storage of a
  `StorageConvertible`, or the type's own `typealias StoredColumn = Int32`. `storeAs:` stays for a
  column whose optionality differs from the property's, an `Int` stored in another width,
  collections and coders (`StorageCoder`). A non-optional collection gets an optional column and
  reads empty for `nil`; it gets no equality member, sort or field, like a column holding `Any` or
  one declared `.opaque`. A coded column is compared through its coder's encoding.
- `StorageConvertible`, `EmptyStorageConvertible`, `InfallibleStorageConvertible` and
  `NilStorageConvertible` describe how a value converts to its column.
- The `default:` is the accessor's fallback for an undecodable value; on GRDB it is also the
  column's value for a new object (a column without one takes its type's `columnDefault()`: `""`,
  `0`, `false`, `nil`, an empty collection, 1970 for a `Date`). A column stored in another form
  also gets a stored-form assignment, `.kind(stored: "drone")`, and `note.stored.kind` reads it.

`@Entity` then generates, from these declarations:

- `Note.Query`: `.text(_:)` taking a value or a `Match<String>`, `.order(_:)` typed `Int`,
  `.kind(_:)` typed `Kind`, `.cue(_:)` taking a `Cue?`, a `Match<Cue?>` or a `Cue.Query`,
  `.tags(_:)` taking a `CollectionMatch<Tag>`;
- `Note.Sort`: `.text`, `.order`, `.kind`;
- `Note.AttributeAssignment`: `.text("x")`, `.order(3)`, `.kind(.marker)`, encoded to their stored
  form, for the batch requests;
- `Note.Assignment`: the same plus the relationships, `.cue(cue)`, `.tags(tags)`, for one object;
- `Note.Columns`: one `Column` per attribute and relationship, its storage key and stored type
  (a to-one is typed by the engine: the object on Core Data, `Cue.ID?` on GRDB); a final entity's
  lists them all as `allColumns`;
- static fields for the expression form and the column names: `Note.order > 2`, `Note.order.key`;
- `note.stored`: the same columns read on one object in their stored form;
- on Core Data, the `@NSManaged` storage and `idKey`; on GRDB, `Note.Record`, `note.record`, the
  storage hooks, `tableName`, `idKey`, the hierarchy's `typeColumn`/`typeValue`/`parentEntityType`,
  the schema's definitions and one `ToManyRelation` per to-many (`Note.tagsRelation`).

On Core Data, storage written by hand (`@NSManaged var a_kind: String`) is read too, exposed by
`@Stored(\Note.a_kind, default: Kind.text) var kind: Kind` or by a read-only accessor named after
it without its prefix; `@StorageOnly` leaves a property out, `generatesAccessors: false` stops the
accessors when they live in extensions.

### Observing the reads

An entity conforming to `AccessObserving` is told of each read before it happens
(`willAccess(_ column:)`), to load lazily or count accesses.

### Fake objects in tests

```swift
extension Note: FakeProviding {
    static func fakeID() -> String { UUID().uuidString }
    static func faker(in context: DatabaseContext<Schema>) -> Faker {
        Faker().text("Note").order(0).cue(try Cue.fake(in: context))
    }
}

let note = try Note.fake([.kind(.marker)], in: context)                 // the given values, the faker filling the others
let notes = try Note.fakes(count: 3, in: context) { index in [.order(index)] }
```

## Entity hierarchies

A non-final entity gets classes instead of structs, and a sub-entity (`parent: Asset.self`,
which must be its superclass) gets classes inheriting from its parent's: `Lens.Query.mount("PL")`
beside the inherited `.name("x")`, and entry points taking its own types
(`Lens.fetch(matching: [.mount("PL")], in:)`). Core Data reads the hierarchy from the model; GRDB
stores it in one table told apart by a type column:

```swift
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", table: "asset", typeColumn: "kind", abstract: true)
class Asset: DatabaseEntity, IdentifiableDatabaseObject { … }

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_", parent: Asset.self, typeValue: "lens")
final class Lens: Asset { … }
```

A fetch on the root returns every row wrapped in its class; a sub-entity's fetch filters on its type
values. `create` refuses an abstract entity; the identifier belongs to the root, another
sub-entity's row holding it counts as taken. An identifier can change (a local object given its server's, its id column set): on GRDB
the save re-keys the row and the rows naming it (to-one columns, join tables), and the loaded objects follow.

## Writing values

```swift
try Note.insert([[.id("n1"), .text("Intro"), .order(1)], [.id("n2"), .text("Outro"), .order(2)]], in: context)
try Note.update(matching: .kind(.marker), set: [.order(0)], in: context)
note.update(with: [.text("Edited"), .kind(.marker), .cue(cue)])
let values = Note.AttributeAssignment.values([.order(3)])                // ["a_sortOrder": Int32(3)]
```

Batch requests can't set relationships: they take `AttributeAssignment`s. On one object,
`update(with:)` takes `Assignment`s, relationships included, and calls `didUpdate()` once.

## Queries

```swift
let notes = try Note.fetch(matching: [.isPinned(true), .score(.greaterThan(2))], sortedBy: [.score.descending], limit: 20, in: context)
let urgent = try Note.fetch(matching: Note.kind == .warning && (Note.score > 2 || !.isPinned(true)), in: context)

// Relationships: a to-one traversal, a collection match.
let inScene = try Note.count(matching: .cue(.track(.scene(.id(sceneId)))), in: context)
let tagged  = try Note.fetch(matching: .tags(.any(.name(.hasPrefix("cam", .caseInsensitive)))), in: context)

// Escape hatches, the engine's own.
let custom = try Note.fetch(matching: Note.Query(unsafeFormat: "a_text MATCHES %@", pattern), in: context)   // Core Data
let raw = try Note.fetch(matching: Note.Query(unsafeSQL: "a_text GLOB ?", [pattern]), in: context)           // GRDB
```

The same tree renders to `r_cue.r_track.r_scene.a_id == %@` and `SUBQUERY(…)` on Core Data, to
`IN (SELECT …)` and correlated `EXISTS` / `COUNT` on GRDB. Text operators are case- and
diacritic-sensitive unless `.caseInsensitive` / `.diacriticInsensitive` (Core Data's `[cd]`); `.like` takes `*` and
`?` as wildcards, `.matches` a regular expression. GRDB folds both sides with Foundation's folding (the
`DATABASEKIT_FOLD` function every connection of a `Database` registers, `Database.foldFunction` for a bare one),
beyond ASCII; `.matches` ignores the case through the expression (`(?i)`), the diacritics by folding.

A `Request` bundles a query, a sort and a limit:

```swift
extension Note {
    static func request(projectId: String) -> Request<Note> {
        Request(matching: .projectId(projectId), sortedBy: [.createdAt])
    }
}
let notes = try Note.fetch(request: Note.request(projectId: id).limited(to: 20), in: context)
```

| Returns | Throws | Logs, returns empty |
|---|---|---|
| `[Self]` | `fetch(matching:sortedBy:limit:in:)` | `fetchOrEmpty(matching:…)` |
| `Self?` | `fetchFirst(matching:sortedBy:in:)` | `fetchFirstOrNil(matching:…)` |
| `Self?` by id | `fetchFirst(id:in:)` | `fetchFirstOrNil(id:in:)` |
| `Self` by id, `notFound` otherwise | `fetch(id:in:)` | — |
| `[Self]` by ids | `fetch(ids:in:)` | `fetchOrEmpty(ids:in:)` |
| `Int` / `Bool` | `count(matching:in:)`, `exists(matching:in:)` | — |

### Creating

```swift
let note = try Note.create(id: "n1", in: context)          // alreadyExists when taken, didCreate() once the id is set
let tag = try Tag.fetchOrCreate(id: "t1", in: context)      // didCreate() only when it inserts
```

### Soft delete

```swift
extension Entry: SoftDeletable {
    static var softDeletion: SoftDeletion { .flag("a_deleted") }   // or .date("a_deletedAt")
}
```

Every fetch built from a typed query leaves the marked objects out, `withDeleted()` keeps them,
`.deleted(true)` finds them, a fetch by identifier finds them too; the batch requests respect the
mark. Relationships filter them, and whatever a `RelationshipFiltering` target excludes, unless
declared `.unfiltered`.

### References and contexts

```swift
let reference = note.reference                              // Sendable, by identifier
try await database.enqueueBackgroundTaskAndSave { context in
    guard let note = try reference.resolve(in: context) else { return }
}
let mine = note.in(otherContext)
```

## Background work

```swift
let count = try await database.enqueueBackgroundTaskAndSave(label: "import") { context in
    try Note.insert(rows, in: context)
    return try Note.count(in: context)
}
```

- Every task gets a fresh context and saves it when it has changes; a thrown error rolls back.
  `enqueueBackgroundTask`, `perform` and `performInBackground` don't save.
- Core Data: tasks of one label run serially, labels run concurrently, `priority:` reorders waiting
  tasks; `clear()` abandons the queued tasks of its own database and waits for the running ones.
  Databases given the same `DatabaseQueues` share their labels.
- GRDB: one write at a time, reads concurrent; `label:` and `priority:` are accepted and ignored.
  The objects of a task are zombies once it returned: keep a `reference`, or read them in the view
  context.

## The view context

`database.viewContext` is the main actor's context on both engines: its objects stay valid across
`await`s and tasks, its changes are written by `save()`, and the background writes refresh it.

```swift
@MainActor
func show(_ id: Note.ID) async throws {
    let context = database.viewContext
    let note = try Note.fetch(id: id, in: context)
    try await database.enqueueBackgroundTaskAndSave { context in
        try Note.fetch(id: id, in: context).title = "Renamed"
    }
    await database.refreshedViewContext()                   // GRDB only: the refresh delivered
    print(note.title, note.tags.count)                      // "Renamed", read lazily
    note.isPinned = true
    try context.save()
}
```

Core Data's is the container's main-queue context, merging the background saves. GRDB's holds no
connection and has its own rules:

- **Main actor.** `viewContext` is `@MainActor`; made on the first request, once per opened store.
  After a `clear()` a new one replaces it and the former one's objects are zombies, as Core Data's
  after a reset.
- **Lazy reads.** Each lookup, relationship or fetch the context needs runs a short synchronous read
  of the store on the main actor. `context.db` throws `DatabaseError.connectionUnavailable`;
  `context.withConnection { db in … }` runs raw SQL in a read (in every context).
- **Saved before a query.** Changes are tracked as in a work and `save()` commits them in one
  transaction. A fetch, a count, a relationship read or a lookup of a row not loaded yet writes the
  pending changes first, in the transaction it reads in: the changes are written at the latest when
  the context next reads, as if saved (Core Data includes them unsaved). A many-to-many change and the
  rows of a batch delete not loaded are written at once, with the pending changes. A failed save rolls back and leaves the changes pending.
- **Refreshed after the background writes.** When a work's write commits, the context forgets the
  to-many relationships of the tables touched, reloads the columns of the loaded objects whose row
  changed — those with pending changes keep them — and deletes those whose row is gone (zombies).
  Rows changed without the work's objects (a batch delete, a foreign key set to `NULL`, raw SQL in
  the work) reload every loaded object of their table. A write made on the main thread
  (`performAndSave`) refreshes the context before returning; one made elsewhere schedules the
  refresh on the main actor, in order, and `refreshedViewContext()` awaits it. Writes through
  `database.writer` directly don't refresh it.
- **Not reentrant.** A view context's read inside a work running synchronously on the main thread
  (`performAndSave { … viewObject.tags … }`) would open a read inside the write: GRDB traps. Read
  what the work needs inside the work.

## Observing

Core Data: `FetchController<Note>(matching: .isPinned(true), sortedBy: [.score], in: database)` observes a
request on the view context and coalesces changes (`onChange`, `refetch()`). GRDB: observe with
GRDB's `ValueObservation` on `database.writer`.

### Before a save

`database.observeWillSave { context, changes in … }` is called whenever a context of the database is
about to save, with what it saves (`ContextChanges`: `inserted`, `updated`, `deleted`) — Core Data's
`NSManagedObjectContextWillSave`, on both engines. It runs on the context's queue (GRDB: in the write
transaction); what it changes is saved with the rest and doesn't call it again: the place for
derived rows kept in step with their sources, such as search indexes.

- An object is *updated* when its own stored values changed — an attribute or a to-one
  relationship; one changed only through a to-many relationship isn't.
- GRDB: a work reports at each `save()` and when it returns, with what it changed since its last
  save (what a query's flush wrote included); the view context before each of its write
  transactions (`save()`, a query's flush).
- Batch requests, and contexts made on a bare connection (`DatabaseContext(unsafe:)`, GRDB), don't
  report.

## Clearing and exporting

`clear()` calls `willClear`, destroys and recreates the store — seeded again when there is a
`seedStoreURL` — then calls `didClear` and posts `Database.didClearNotification`.
`exportStore(to:)` writes what is saved to a single SQLite file: the file to bundle as a seed.

## Testing

```swift
import Testing
import DatabaseKitGRDBTestSupport     // or DatabaseKitCoreDataTestSupport

struct NoteTests {
    let database = Database<AppSchema>.ephemeral()

    @Test func pinning() throws {
        try database.resetForNextTest()                      // setup on first use, clear afterwards
        try database.performAndSave { context throws in
            try Note.create(id: "n1", in: context).isPinned = true
        }
    }
}
```

`RecordingLogger` captures what the database logs. The package's own tests run on both engines;
the GRDB macro expansions are checked against fixtures recorded with
`DATABASEKIT_RECORD_FIXTURES=1 swift test`.

## One entity file for both engines

`Examples/Portable` builds `Shared/PortableNote.swift` with a Core Data host and a GRDB host: the
file inherits from `EntityBase`, leaves `store:` to its default and imports the engine `canImport`
finds; each host declares the entities' schema its own way. What to know:

- `#if canImport(DatabaseKitGRDB)` decides in a host that links one engine. The package's own tests
  build both, so their entities name the store.
- A conformance whose requirement is an operator (`Comparable`) is declared in an extension of an
  `.automatic` entity: the compiler resolves it twice when the class body holds the `#if` blocks.
- `Columns` and `stored` type a to-one by the engine: the object on Core Data, the identifier on
  GRDB. Code reading them is engine-specific; `Query`, `Sort`, the assignments and the fields read
  the same.

## Core Data or GRDB?

| | Core Data | GRDB |
|---|---|---|
| Platforms | Apple | Apple, Linux, Android |
| Model | an `.xcdatamodeld`, lightweight migrations | tables derived from the entities, migrations in code |
| Entities | `NSManagedObject` subclasses, `@NSManaged` storage | `DatabaseEntity` subclasses, a generated `Record` |
| Hierarchies | parent entities in the model | `typeColumn:` / `typeValue:` / `parent:`, one table |
| Predicates | `NSPredicate` | SQL |
| View context | merged by Core Data | lazy reads, saved before a query, refreshed after each work's write |
| `FetchController` | yes | none: `ValueObservation` |
| Queues | serial by label, priorities | GRDB's writer |
| Contexts | typed by schema | typed by schema |

## License

MIT — see [LICENSE](LICENSE).
