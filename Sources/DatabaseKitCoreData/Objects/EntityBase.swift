#if canImport(CoreData)
import CoreData

/// The base class of the engine's entities: what an entity file shared with another engine
/// inherits from, `final class Note: EntityBase, IdentifiableDatabaseObject`.
public typealias EntityBase = NSManagedObject
#endif
