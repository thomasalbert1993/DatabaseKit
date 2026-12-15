import Foundation
import GRDB

/// What a work's write changed, by table: what the view context reads again once the write
/// committed (Core Data's merge of a background save).
///
/// The rows the work's graph wrote are known by identifier; the rows changed another way — a
/// batch delete of objects never loaded, the `ON DELETE SET NULL` of a foreign key, raw SQL on the
/// connection — are only known by table, and every loaded object of such a table is read again.
struct StoreChanges: Sendable {

    /// The identifiers of the rows the graph inserted, updated or deleted, by table.
    var rows: [String: Set<DatabaseValue>] = [:]

    /// The entity tables with rows changed that the graph can't name.
    var unknownTables: Set<String> = []

    /// The tables whose to-many relationships may have changed without a row of theirs changing
    /// (a join table written): their cached relations are forgotten.
    var relationTables: Set<String> = []

    /// Whether the write changed nothing.
    var isEmpty: Bool {
        rows.isEmpty && unknownTables.isEmpty && relationTables.isEmpty
    }

    /// Every table the write touched: the cached relations of each are forgotten.
    var tables: Set<String> {
        Set(rows.keys).union(unknownTables).union(relationTables)
    }

    /// The changes of a write: the rows its graph wrote, checked against every row change SQLite
    /// reported. A table with more rows changed than the graph wrote (or one the graph never
    /// wrote) has unknown rows; a join table touches the tables of its owners and targets.
    ///
    /// - Parameter written: The identifiers the graph wrote, by table.
    /// - Parameter observed: The row ids SQLite reported changed, by table.
    /// - Parameter registry: The schema's entities and join tables.
    init(
        written: [String: Set<DatabaseValue>],
        observed: [String: Set<Int64>],
        registry: EntityRegistry
    ) {
        rows = written
        let entityTables = Dictionary(registry.tables.map { ($0.name.lowercased(), $0.name) }, uniquingKeysWith: { first, _ in first })
        let joinTables = Dictionary(registry.joinTables.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        for (observedTable, rowIDs) in observed {
            let name = observedTable.lowercased()
            if let table = entityTables[name] {
                if rowIDs.count > (written[table]?.count ?? 0) {
                    unknownTables.insert(table)
                }
            } else if let join = joinTables[name] {
                relationTables.insert(join.ownerTable)
                relationTables.insert(join.targetTable)
            }
        }
    }

    /// No change.
    init() {
    }
}

/// Collects the rows every statement of a transaction changes (SQLite's update hook, foreign key
/// actions included), by table: what tells `StoreChanges` the rows the graph didn't write.
final class ChangedRowsObserver: TransactionObserver {

    /// The row ids changed, by table as SQLite names it.
    private(set) var rowIDs: [String: Set<Int64>] = [:]

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        true
    }

    func databaseDidChange(with event: DatabaseEvent) {
        rowIDs[event.tableName, default: []].insert(event.rowID)
    }

    func databaseDidCommit(_ db: GRDB.Database) {
    }

    func databaseDidRollback(_ db: GRDB.Database) {
        rowIDs.removeAll()
    }
}
