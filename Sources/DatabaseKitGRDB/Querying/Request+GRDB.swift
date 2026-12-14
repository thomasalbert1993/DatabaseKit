import Foundation

extension IdentifiableDatabaseObject where Self: DatabaseEntity {

    /// The objects a typed request returns.
    public static func fetch(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> [Self] {
        try fetchRows(request.query, sortedBy: request.sorts, limit: request.limit, in: context)
    }

    /// The first object a typed request returns, in its order.
    public static func fetchFirst(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> Self? {
        try fetch(request: request.limited(to: 1), in: context).first
    }

    /// How many objects a typed request returns, its limit aside.
    public static func count(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> Int {
        try countRows(request.query, limit: nil, in: context)
    }

    /// Whether a typed request returns an object, counting no further than one.
    public static func exists(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> Bool {
        try countRows(request.query, limit: 1, in: context) > 0
    }

    /// The objects a typed request returns, an empty array when the fetch fails (logged).
    public static func fetchOrEmpty(request: Request<Self>, in context: DatabaseContext<Schema>) -> [Self] {
        logged(in: context, "fetch \(entityName)") { try fetch(request: request, in: context) } ?? []
    }

    /// The first object a typed request returns, `nil` when there is none or the fetch fails (logged).
    public static func fetchFirstOrNil(request: Request<Self>, in context: DatabaseContext<Schema>) -> Self? {
        fetchOrEmpty(request: request.limited(to: 1), in: context).first
    }
}
