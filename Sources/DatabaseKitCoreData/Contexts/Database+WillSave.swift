#if canImport(CoreData)
@preconcurrency import CoreData // the notification hands its context over on the context's queue

extension Database {

    /// A handler of `observeWillSave(_:)`: the context about to save, and what it saves.
    public typealias WillSaveHandler = @Sendable (DatabaseContext<Schema>, ContextChanges) -> Void

    /// Registers a handler called whenever a context of the database is about to save, with what
    /// it saves: the view context, a task's, one made by `makeBackgroundContext()` or wrapped with
    /// `DatabaseContext(unsafe:)` — any context of the store's coordinator
    /// (`NSManagedObjectContextWillSave`).
    ///
    /// The handler runs on the context's queue, before the save: what it changes in the context is
    /// saved with the rest, and doesn't call it again. A batch request doesn't call it (no context
    /// saves). The handler is kept as long as the database.
    ///
    /// - Parameter handler: The handler.
    public func observeWillSave(_ handler: @escaping WillSaveHandler) {
        let coordinator = persistentContainer.persistentStoreCoordinator
        state.withLock { state in
            state.willSaveHandlers.append(handler)
            guard state.willSaveObservation == nil else {
                return
            }
            let token = NotificationCenter.default.addObserver(
                forName: .NSManagedObjectContextWillSave,
                object: nil,
                queue: nil // posted on the saving context's queue: handled there
            ) { [weak self] notification in
                guard let self,
                      let context = notification.object as? NSManagedObjectContext,
                      context.persistentStoreCoordinator === coordinator else {
                    return
                }
                contextWillSave(context)
            }
            state.willSaveObservation = WillSaveObservation(token: token)
        }
    }

    /// Hands a context's pending changes to the handlers, on its queue.
    private func contextWillSave(_ context: NSManagedObjectContext) {
        let handlers = state.withLock { $0.willSaveHandlers }
        guard !handlers.isEmpty else {
            return
        }
        let changes = ContextChanges(
            inserted: context.insertedObjects.compactMap { $0 as? any DatabaseObject },
            updated: context.updatedObjects.filter(Self.hasOwnChanges).compactMap { $0 as? any DatabaseObject },
            deleted: context.deletedObjects.compactMap { $0 as? any DatabaseObject }
        )
        guard !changes.isEmpty else {
            return
        }
        let databaseContext = DatabaseContext<Schema>(context)
        for handler in handlers {
            handler(databaseContext, changes)
        }
    }

    /// Whether an updated object's own stored values changed: an attribute or a to-one
    /// relationship, not only a to-many one (as GRDB, which writes no row of the object then).
    private static func hasOwnChanges(_ object: NSManagedObject) -> Bool {
        let properties = object.entity.propertiesByName
        return object.changedValues().keys.contains { key in
            switch properties[key] {
                case let relationship as NSRelationshipDescription:
                    return !relationship.isToMany
                case is NSAttributeDescription:
                    return true
                default:
                    return false
            }
        }
    }
}

/// The observation of the contexts' saves, removed with the database.
final class WillSaveObservation: @unchecked Sendable { // the token is only read to remove it

    private let token: any NSObjectProtocol

    init(token: any NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
#endif
