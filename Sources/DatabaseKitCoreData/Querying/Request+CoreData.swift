#if canImport(CoreData)
import CoreData

/// `NSFetchRequest`, named through the engine: the code `@Entity` generates spells its types with
/// the module, so that it compiles in a file that doesn't import Core Data.
public typealias EntityFetchRequest<Result: NSFetchRequestResult> = NSFetchRequest<Result>

extension Request where Root: NSManagedObject {

    /// The Core Data request, a new one at each call.
    public var nsFetchRequest: NSFetchRequest<Root> {
        let request = NSFetchRequest<Root>(entityName: Root.entityName)
        request.predicate = Root.filteredPredicate(query)
        request.sortDescriptors = sorts.map(\.nsSortDescriptor)
        if let limit {
            request.fetchLimit = limit
        }
        return request
    }
}

extension DatabaseObject where Self: NSManagedObject {

    /// The objects a typed request returns.
    public static func fetch(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> [Self] {
        try fetch(request: request.nsFetchRequest, in: context)
    }

    /// The first object a typed request returns, in its order.
    public static func fetchFirst(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> Self? {
        try fetch(request: request.limited(to: 1), in: context).first
    }

    /// How many objects a typed request returns, its limit aside.
    public static func count(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> Int {
        try context.count(for: request.limited(to: nil).nsFetchRequest)
    }

    /// Whether a typed request returns an object, counting no further than one.
    public static func exists(request: Request<Self>, in context: DatabaseContext<Schema>) throws -> Bool {
        try context.count(for: request.limited(to: 1).nsFetchRequest) > 0
    }

    /// The objects a typed request returns, an empty array when the fetch fails (logged).
    public static func fetchOrEmpty(request: Request<Self>, in context: DatabaseContext<Schema>) -> [Self] {
        fetchOrEmpty(request: request.nsFetchRequest, in: context)
    }

    /// The first object a typed request returns, `nil` when there is none or the fetch fails (logged).
    public static func fetchFirstOrNil(request: Request<Self>, in context: DatabaseContext<Schema>) -> Self? {
        fetchOrEmpty(request: request.limited(to: 1), in: context).first
    }
}
#endif
