#if canImport(CoreData)
import CoreData

/// A schema over a Core Data model: the `DatabaseSchema` of a `Database` of this engine.
///
/// ```swift
/// enum LibrarySchema: CoreDataSchema {
///     nonisolated(unsafe) static let model = NSManagedObjectModel(contentsOf: modelURL)!
/// }
/// ```
///
public protocol CoreDataSchema: DatabaseSchema {

    /// The managed object model of the schema, loaded once.
    static var model: NSManagedObjectModel { get }
}
#endif
