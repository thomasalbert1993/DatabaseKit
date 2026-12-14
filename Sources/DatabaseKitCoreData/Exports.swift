#if canImport(CoreData)
// The core — protocols, typed queries, conversions, macro declarations — comes with the engine:
// `import DatabaseKitCoreData` is enough for an entity file.
@_exported import DatabaseKit
// The framework too: an entity declares `NSManagedObject` members and conformances without importing it itself.
@_exported import CoreData
#endif
