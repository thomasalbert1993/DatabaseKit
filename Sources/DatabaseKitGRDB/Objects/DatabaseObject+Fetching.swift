import Foundation
import GRDB

extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    //-------------------
    // MARK: SQL
    //-------------------

    /// The `SELECT` of the entity's rows matching a query, in an order, limited: the type filter of
    /// a hierarchy and the soft-deletion filter applied.
    static func selectFragment(_ query: Query?, sortedBy sorts: [Sort], limit: Int?, selecting selection: String, in context: DatabaseContext<Schema>) -> SQLFragment {
        let registry = context.graph.registry
        let alias = tableName
        var conditions: [SQLFragment] = []
        if let typeColumn, registry.isHierarchy(table: tableName) {
            let values = registry.typeValues(of: self)
            let placeholders = Array(repeating: "?", count: values.count).joined(separator: ", ")
            conditions.append(SQLFragment("\(alias.quotedDatabaseIdentifier).\(typeColumn.quotedDatabaseIdentifier) IN (\(placeholders))", StatementArguments(values)))
        }
        if let filtered = filteredFragment(query, alias: alias, registry: registry) {
            conditions.append(filtered)
        }
        var sql = "SELECT \(selection) FROM \(tableName.quotedDatabaseIdentifier) \(alias.quotedDatabaseIdentifier)"
        var arguments = StatementArguments()
        if !conditions.isEmpty {
            let joined = SQLFragment.joined(conditions, by: "AND")
            sql += " WHERE \(joined.sql)"
            arguments += joined.arguments
        }
        if !sorts.isEmpty {
            sql += " ORDER BY " + sorts.map { $0.expression.sql(prefix: "\(alias.quotedDatabaseIdentifier).") }.joined(separator: ", ")
        }
        if let limit {
            sql += " LIMIT \(limit)"
        }
        return SQLFragment(sql, arguments)
    }

    /// The objects of the rows a query matches.
    static func fetchRows(_ query: Query?, sortedBy sorts: [Sort], limit: Int?, in context: DatabaseContext<Schema>) throws -> [Self] {
        let select = selectFragment(query, sortedBy: sorts, limit: limit, selecting: "\(tableName.quotedDatabaseIdentifier).*", in: context)
        return try context.graph.objects(Self.self, sql: select.sql, arguments: select.arguments)
    }

    /// How many rows a query matches, at most `limit`.
    static func countRows(_ query: Query?, limit: Int?, in context: DatabaseContext<Schema>) throws -> Int {
        let select = selectFragment(query, sortedBy: [], limit: limit, selecting: "1", in: context)
        return try context.graph.withConnection { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (\(select.sql))", arguments: select.arguments) ?? 0
        }
    }


    //-------------------
    // MARK: Throwing
    //-------------------

    /// The objects matching every query, sorted.
    public static func fetch(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: DatabaseContext<Schema>) throws -> [Self] {
        try fetchRows(Query.all(of: queries), sortedBy: sorts, limit: limit, in: context)
    }

    /// The objects matching the query, sorted.
    public static func fetch(matching query: Query, sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: DatabaseContext<Schema>) throws -> [Self] {
        try fetch(matching: [query], sortedBy: sorts, limit: limit, in: context)
    }

    /// The first object matching every query, in the sort order.
    public static func fetchFirst(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], in context: DatabaseContext<Schema>) throws -> Self? {
        try fetch(matching: queries, sortedBy: sorts, limit: 1, in: context).first
    }

    /// The first object matching the query, in the sort order.
    public static func fetchFirst(matching query: Query, sortedBy sorts: [Sort] = [], in context: DatabaseContext<Schema>) throws -> Self? {
        try fetchFirst(matching: [query], sortedBy: sorts, in: context)
    }

    /// How many objects match every query.
    public static func count(matching queries: [Query] = [], in context: DatabaseContext<Schema>) throws -> Int {
        try countRows(Query.all(of: queries), limit: nil, in: context)
    }

    /// How many objects match the query.
    public static func count(matching query: Query, in context: DatabaseContext<Schema>) throws -> Int {
        try count(matching: [query], in: context)
    }

    /// Whether an object matches every query, counting no further than one.
    public static func exists(matching queries: [Query] = [], in context: DatabaseContext<Schema>) throws -> Bool {
        try countRows(Query.all(of: queries), limit: 1, in: context) > 0
    }

    /// Whether an object matches the query, counting no further than one.
    public static func exists(matching query: Query, in context: DatabaseContext<Schema>) throws -> Bool {
        try exists(matching: [query], in: context)
    }


    //-------------------
    // MARK: Logged
    //-------------------

    /// The objects matching every query, an empty array when the fetch fails (logged).
    public static func fetchOrEmpty(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: DatabaseContext<Schema>) -> [Self] {
        logged(in: context, "fetch \(entityName)") { try fetch(matching: queries, sortedBy: sorts, limit: limit, in: context) } ?? []
    }

    /// The objects matching the query, an empty array when the fetch fails (logged).
    public static func fetchOrEmpty(matching query: Query, sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: DatabaseContext<Schema>) -> [Self] {
        fetchOrEmpty(matching: [query], sortedBy: sorts, limit: limit, in: context)
    }

    /// The first object matching every query, `nil` when there is none or the fetch fails (logged).
    public static func fetchFirstOrNil(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], in context: DatabaseContext<Schema>) -> Self? {
        logged(in: context, "fetch first \(entityName)") { try fetchFirst(matching: queries, sortedBy: sorts, in: context) } ?? nil
    }

    /// The first object matching the query, `nil` when there is none or the fetch fails (logged).
    public static func fetchFirstOrNil(matching query: Query, sortedBy sorts: [Sort] = [], in context: DatabaseContext<Schema>) -> Self? {
        fetchFirstOrNil(matching: [query], sortedBy: sorts, in: context)
    }


    //-------------------
    // MARK: Raw SQL
    //-------------------

    /// The objects of the rows a `SELECT` returns. The escape hatch of the typed queries: the
    /// statement selects the entity's table, every column.
    public static func fetch(sql: String, arguments: StatementArguments = StatementArguments(), in context: DatabaseContext<Schema>) throws -> [Self] {
        try context.graph.objects(Self.self, sql: sql, arguments: arguments)
    }

    /// The objects of the rows a `SELECT` returns, an empty array when the fetch fails (logged).
    public static func fetchOrEmpty(sql: String, arguments: StatementArguments = StatementArguments(), in context: DatabaseContext<Schema>) -> [Self] {
        logged(in: context, "fetch \(entityName)") { try fetch(sql: sql, arguments: arguments, in: context) } ?? []
    }


    //-------------------
    // MARK: Values
    //-------------------

    /// Sets the values by storage key and calls `didUpdate()`.
    public func update(with values: [String: Any]) {
        for (key, value) in values {
            setStorageValue(value is NSNull ? nil : value, forKey: key)
        }
        didUpdate()
    }

    /// Sets typed attributes and relationships, `[.order(3), .kind(.marker), .reel(reel)]`, and
    /// calls `didUpdate()`.
    public func update(with assignments: [Assignment]) {
        for assignment in assignments {
            setStorageValue(assignment.storageValue, forKey: assignment.storageKey)
        }
        didUpdate()
    }

    static func logged<T>(in context: DatabaseContext<Schema>, _ description: String, _ work: () throws -> T) -> T? {
        do {
            return try work()
        }
        catch {
            context.logger?.error("Failed to \(description)", error)
            return nil
        }
    }
}
