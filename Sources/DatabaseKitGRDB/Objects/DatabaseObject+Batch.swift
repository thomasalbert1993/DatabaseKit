import Foundation
import GRDB

extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    /// Deletes every object matching the query: the loaded ones through the context's graph (what
    /// goes with them too), the others by one `DELETE`.
    public static func deleteAll(matching query: Query = .all, in context: DatabaseContext<Schema>) throws {
        let select = selectFragment(query, sortedBy: [], limit: nil, selecting: "1", in: context)
        // The condition of the select, on the table's own alias
        guard let range = select.sql.range(of: " WHERE ") else {
            try context.graph.deleteAll(table: tableName, where: .true)
            return
        }
        let condition = String(select.sql[range.upperBound...])
        try context.graph.deleteAll(table: tableName, where: SQLFragment(condition.replacingOccurrences(of: "\(tableName.quotedDatabaseIdentifier).", with: "\(tableName.quotedDatabaseIdentifier).") , select.arguments))
    }

    /// Deletes every row a raw condition matches. The escape hatch of the typed queries: the
    /// condition names the table's columns, unqualified.
    public static func deleteAll(whereSQL condition: String, arguments: StatementArguments = StatementArguments(), in context: DatabaseContext<Schema>) throws {
        try context.graph.deleteAll(table: tableName, where: SQLFragment(condition, arguments))
    }

    /// Inserts rows from dictionaries of attribute values by storage key, then calls
    /// `didCreate()` on each: the identifier under `idKey`.
    public static func insert(_ values: [[String: Any]], in context: DatabaseContext<Schema>) throws {
        for row in values {
            guard let id = row[idKey] as? ID else {
                throw DatabaseError.notFound(entity: entityName, id: "missing \(idKey) in a batch row")
            }
            let object = try create(id: id, in: context)
            var others = row
            others[idKey] = nil
            object.update(with: others)
        }
    }

    /// Inserts rows of typed values: `[[.id("a"), .order(1)], [.id("b"), .order(2)]]`.
    public static func insert(_ rows: [[AttributeAssignment]], in context: DatabaseContext<Schema>) throws {
        try insert(rows.map(AttributeAssignment.values), in: context)
    }

    /// Sets typed values on every object matching the query: `set: [.isPinned(true)]`.
    public static func update(matching query: Query, set assignments: [AttributeAssignment], in context: DatabaseContext<Schema>) throws {
        try update(matching: query, AttributeAssignment.values(assignments), in: context)
    }

    /// Sets attribute values on every object matching the query, through the context's graph: the
    /// loaded objects see the change.
    public static func update(matching query: Query, _ values: [String: Any], in context: DatabaseContext<Schema>) throws {
        guard !values.isEmpty else { return }
        for object in try fetch(matching: query, in: context) {
            object.update(with: values)
        }
    }
}
