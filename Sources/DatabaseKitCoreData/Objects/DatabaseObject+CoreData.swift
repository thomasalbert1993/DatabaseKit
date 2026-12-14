#if canImport(CoreData)
import CoreData

extension DatabaseObject where Self: NSManagedObject {

    /// Inserts a new object in a context of the entity's schema.
    public init(context: DatabaseContext<Schema>) {
        self.init(context: context.nsContext)
    }

    /// Whether the entity is abstract in the context's model: only its sub-entities have objects.
    public static func isAbstract(in context: DatabaseContext<Schema>) -> Bool {
        NSEntityDescription.entity(forEntityName: entityName, in: context.nsContext)?.isAbstract ?? false
    }
}
#endif
