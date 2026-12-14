#if canImport(CoreData)
@preconcurrency import CoreData // the contexts run the closures on their queue; Core Data is not annotated for Sendable yet

extension DatabaseObjectReference where Object: NSManagedObject {

    /// The object in a context, `nil` when there is none with the identifier.
    public func resolve(in context: DatabaseContext<Object.Schema>) throws -> Object? {
        try Object.fetchFirst(id: id, in: context)
    }
}

extension Sequence {

    /// The objects in a context, in the order of the references, those that no longer exist left
    /// out. One fetch.
    public func resolve<Object: NSManagedObject>(in context: DatabaseContext<Object.Schema>) throws -> [Object] where Element == DatabaseObjectReference<Object> {
        let ids = map(\.id)
        let objects = try Object.fetch(ids: ids, in: context)
        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}


//-------------------
// MARK: Contexts
//-------------------

extension DatabaseObject where Self: NSManagedObject {

    /// The same object in another context, `nil` when it doesn't exist there — deleted, or never
    /// saved: an object with a temporary identifier only lives in its own context.
    public func `in`(_ context: DatabaseContext<Schema>) -> Self? {
        if managedObjectContext === context.nsContext {
            return self
        }
        let objectID = objectID
        return (try? context.nsContext.performAndWait { try context.nsContext.existingObject(with: objectID) }) as? Self
    }

    /// The context of the object, `nil` once it was deleted and saved, or its context reset.
    public var databaseContext: DatabaseContext<Schema>? {
        managedObjectContext.map { DatabaseContext<Schema>($0) }
    }

    /// Whether the object lives in the view context of its database.
    public var isInViewContext: Bool {
        guard let managedObjectContext, let database = DatabaseContext<Schema>(managedObjectContext).database else {
            return false
        }
        return managedObjectContext === database.persistentContainer.viewContext
    }
}

extension Sequence where Element: DatabaseObject & NSManagedObject {

    /// The same objects in another context, in order, those that don't exist there left out.
    public func `in`(_ context: DatabaseContext<Element.Schema>) -> [Element] {
        compactMap { $0.in(context) }
    }
}
#endif
