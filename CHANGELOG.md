# Changelog

## 2.7.0 — 2026-12-15

- GRDB: the text operators honour `.diacriticInsensitive`, and `.caseInsensitive` beyond ASCII, as Core Data's
  `[cd]`: both sides folded with Foundation's `folding(options:locale:)` (`DATABASEKIT_FOLD`, registered on every
  connection of a `Database`; `Database.foldFunction` for a bare connection). `.matches` ignores the case through
  `(?i)` and the diacritics by folding. `.hasPrefix` / `.hasSuffix` count the length in Unicode scalars, as SQLite's
  `substr` does (an accented prefix no longer missed).
- GRDB: an entity's identifier changed (its id column set, a local object given its server's) is persisted: the row
  re-keyed, the to-one columns and the join tables naming it updated in the same flush (the foreign keys don't
  cascade updates), the identity map and the loaded objects naming it following — those not written by the flush
  left without changes. An identifier can't be given to two loaded objects.

## 2.6.0 — 2026-12-15

- `Database.observeWillSave(_:)`, on both engines: a handler called whenever a context of the
  database is about to save, with what it saves (`ContextChanges`: the objects inserted, updated
  and deleted) — Core Data's `NSManagedObjectContextWillSave`. It runs on the context's queue (GRDB:
  in the write transaction); what it changes is saved with the rest and doesn't call it again. An
  object is *updated* when its own stored values changed (an attribute or a to-one relationship),
  not when only a to-many relationship did, alike on both engines.
- GRDB: a work reports at each `save()` and when it returns, with what it changed since its last
  save, what a query's flush wrote included (an object inserted then deleted isn't reported); the
  view context before each of its write transactions.

## 2.5.0 — 2026-12-15

A view context on GRDB, as on Core Data: the same code keeps its objects across `await`s on both
engines.

- `Database.viewContext` (GRDB), `@MainActor`: a context made once per opened store, whose objects
  stay valid until a `clear()` replaces it. Its graph holds no connection: each read it needs runs
  a short synchronous read of the store. `save()` commits its changes in one transaction; a query,
  a relationship read or a lookup of a row not loaded writes the pending changes first (they are
  written at the latest when it next reads, as if saved); a many-to-many change or the rows of a
  batch delete not loaded are written at once; a failed save leaves the changes pending.
- The view context is refreshed when a work's write commits, as Core Data merges a background
  save: the to-many relationships of the tables touched read again, the loaded objects whose row
  changed reloaded (unless they have pending changes), those whose row is gone deleted (zombies).
  The rows a work changed without its objects — a batch delete, a foreign key set to `NULL`, raw
  SQL — reload the loaded objects of their table. A write on the main thread refreshes it before
  returning; another schedules the refresh on the main actor, awaited by `refreshedViewContext()`.
- `DatabaseContext.withConnection(_:)` runs raw SQL in every context; `db` throws the new
  `DatabaseError.connectionUnavailable` in the view context. `DatabaseContext.isViewContext`,
  `EntityGraph.isDetached`, `EntityGraph.withConnection(_:)`.
- `@Entity` (GRDB) generates `reloadStorage(from:)`, the columns read again from a row.
- GRDB: a saved context has no changes, as Core Data's — `hasChanges` is `false` after `save()`,
  while a query's flush of the pending changes isn't a save and leaves it `true` in a work.

## 2.4.1 — 2026-12-15

- GRDB: deleting an entity clears the to-one columns naming it on the objects already loaded in the
  work, as `ON DELETE SET NULL` does for the rows (and Core Data's nullify rule): an object written
  again later in the work no longer writes the identifier back and fails the foreign key.

## 2.4.0 — 2026-12-14

- One-to-one relationships on GRDB: `@Relationship(inverseKey:)` on a to-one names the target's
  to-one back, and its setter keeps both columns in step, as Core Data keeps its inverses — the
  former target and the new target's former owner detached. Without it, a to-one is written on its
  own side only, as before.

## 2.3.0 — 2026-12-14

- `@Relationship(…, deleteRule: .cascade)`: on GRDB, `@Entity` generates `cascadeDeletion()`, which
  deletes the targets of the cascading relationships (to-one or to-many) with their owner, the
  parent's first. `.nullify`, the default, keeps them. Core Data ignores it and reads the model's
  delete rules.

## 2.2.0 — 2026-12-14

A many-to-many relationship declared once, on one side.

- `@Relationship(join: .derived)`: the join table named after the entity and the property
  (`Note_tags`), its keys after the tables (`noteId`, `tagId`) — `ownerId` and `targetId` when the
  targets are of the owner's entity. `join:` takes a `JoinTable`; a string literal still names the
  table.
- `inverseKey:` reflects a many-to-many: the key of the targets' `join:` relationship reads the same
  table the other way, and writes it with `access: .readWrite`. The inverse of a to-one is unchanged.
- The `inverseKey:` are checked when the database is set up: a key naming neither a column nor a
  many-to-many of the targets fails `setup()` with `DatabaseError.unknownInverseKey`.

## 2.1.2 — 2026-12-14

- GRDB: an object created through a metatype value of its root (`let type: Asset.Type = Lens.self;
  type.create(id:in:)`) is of the dynamic type, its row of that type's value — as a managed object
  is on Core Data. The graph inserted an object of the static type.

## 2.1.1 — 2026-12-14

- `@Relationship(inverseKey: "r_parent")`: a to-many by the named column of the targets' to-one,
  for a relationship whose targets are of the entity itself (a tree) — a key path into the class
  being expanded (`inverse: \Category.parent`) is a circular reference for the compiler.

## 2.1.0 — 2026-12-14

For an entity module built by Core Data on iOS and by GRDB elsewhere, the engine picked by platform
conditions on its dependencies.

- `DatabaseKitCoreData` and `DatabaseKitCoreDataTestSupport` are declared on every platform: a
  manifest evaluated on Linux can name them under `.when(platforms: [.iOS, …])`. Their sources are
  guarded by `#if canImport(CoreData)` and compile to empty modules where the framework is missing;
  the Core Data test targets stay Apple-only.
- GRDB: an entity's `databaseContext` carries the `Database` whose work loaded it
  (`EntityGraph.database`), `nil` for a bare connection — a host can find what it attached to the
  database from an object, as on Core Data.
- GRDB: `DatabaseEntity` is `CustomStringConvertible` with an overridable `description`
  (`Note(id: 42)`), so a shared entity file writes one `override var description` for both engines.

## 2.0.0 — 2026-12-14

AmphoraKit and GRDBKit merge into **DatabaseKit**: one core, two engines.

### Products

- `DatabaseKit`: the core — protocols, the typed query tree, conversions, the macros.
- `DatabaseKitCoreData`: AmphoraKit's runtime. Re-exports `DatabaseKit` and `CoreData`.
- `DatabaseKitGRDB`: GRDBKit's runtime, over GRDB 7. Re-exports `DatabaseKit` and `GRDB`.
- `DatabaseKitCoreDataTestSupport`, `DatabaseKitGRDBTestSupport`.

### Migrating from AmphoraKit 1.x

- `import AmphoraKit` → `import DatabaseKitCoreData`. The `AmphoraKitMacros` product is gone.
- A schema conforms to `CoreDataSchema` (the model) instead of `DatabaseSchema`, now a marker.
- `DatabaseObject` has no base class: an extension or a generic reaching `NSManagedObject` members
  constrains itself, `extension DatabaseObject where Self: NSManagedObject`.
- `@Entity(store: .coreData, …)` names the engine; without it the macro expands for both engines in
  `#if canImport(DatabaseKitGRDB)` blocks, which a target linking both engines can't use.
- `@Entity` generates `idKey` from an `id` attribute declared with `@Attribute` when the class
  declares none.
- The generated `Query` of a to-one builds `.relation("r_cue", Cue.self, query.expression)`; the
  rendered predicate formats are unchanged.
- `Match.Comparison` and `Match.TextOperator` are `MatchComparison` and `MatchTextOperator`, shared
  by every `Match`.
- `@Relationship(inverse:)`, `join:`, `orderedBy:`, `table:`, `typeColumn:`, `typeValue:` and
  `abstract:` are accepted; Core Data reads the model and ignores them, `orderedBy:` apart, which
  sorts the set in memory.

### Migrating from GRDBKit

- `import GRDBKit` → `import DatabaseKitGRDB`; `GRDBKIT_RECORD_FIXTURES` → `DATABASEKIT_RECORD_FIXTURES`;
  the regular expression function is `DATABASEKIT_REGEXP`.
- An entity conforms to `IdentifiableDatabaseObject` (`DatabaseEntity, IdentifiableDatabaseObject`);
  a schema to `GRDBSchema`, listing `[DatabaseEntity.Type]`.
- A storage needs a prefix or an explicit name: `@Entity` generates one property per column, named
  as the storage, forwarding to the record (what the accessors read); an unprefixed column would
  clash with its accessor.
- `@Stored` names the storage (`\Note.a_kind`); on an entity declared `store: .grdb`, a column of a
  hand-written record (`\Note.Record.a_kind`).
- The entity members the graph reads (`tableName`, `typeColumn`, `typeValue`, `parentEntityType`,
  `isAbstract`, `ownColumnDefinitions`, `joinTableDefinitions`, `toManyRelations`) are class members
  of `DatabaseEntity`, overridden by the generated code.
- A to-many assignment carries a `Set`, like Core Data's.
- `DatabaseKitGRDB` declares `DatabaseError` and `Column` as the core's, shadowing GRDB's.

### Both

- The query tree is one (`QueryExpression`, `QueryNode`, `MatchKind`, `CollectionKind`); each
  engine renders it. `Match` erases to its stored values.
- `SoftDeletable` requires `isSoftDeleted` and `softDeletionDate`, provided by the engines.
- `DatabaseObject` requires `isZombie`, provided by the engines.
- `orderedBy:` on a to-many orders in SQL on GRDB, in memory on Core Data; its sorts are built
  with `Sort(key:ascending:)`.
- `EntityBase` names the engine's base class, for an entity file shared by both engines
  (`Examples/Portable`). A conformance with an operator requirement (`Comparable`) is declared in an
  extension of such an entity.
