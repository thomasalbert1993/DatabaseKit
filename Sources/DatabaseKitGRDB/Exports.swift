/// GRDB comes with DatabaseKitGRDB: an entity file imports DatabaseKitGRDB only, the generated code naming
/// `GRDB.Row` and the records being GRDB records.
@_exported import GRDB
// The core — protocols, typed queries, conversions, macro declarations — comes with the engine:
// `import DatabaseKitGRDB` is enough for an entity file.
@_exported import DatabaseKit

// GRDB has types of the same names: a file importing the engine means the core's.
public typealias DatabaseError = DatabaseKit.DatabaseError
public typealias Column<Root: DatabaseObject, Value> = DatabaseKit.Column<Root, Value>
