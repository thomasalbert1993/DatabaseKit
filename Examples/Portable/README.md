# One entity file, two engines

`Shared/PortableNote.swift` declares `PortableNote` and `PortableTag` once, with `@Entity` left to
its default store (`.automatic`). Two hosts build it: `CoreDataHost` links `DatabaseKitCoreData`,
`GRDBHost` links `DatabaseKitGRDB`. Each host declares the entities' `PortableSchema` its own way —
a model for Core Data, a list of entities for GRDB — and the shared file inherits from `EntityBase`,
the engine's base class.

```sh
(cd CoreDataHost && swift build)
(cd GRDBHost && swift build)
```

The choice happens at compile time, by `#if canImport(DatabaseKitGRDB)`: in a host that links one
engine only. A target linking both engines names the store of each entity (`@Entity(store:)`).
