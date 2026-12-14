import Foundation

/// A `Sendable` handle on an object, by identifier: what crosses queues and actors, resolved again
/// in the context that needs the object (`resolve(in:)`, in the engine's module).
///
/// ```swift
/// let reference = note.reference                       // on the note's queue
/// try await database.enqueueBackgroundTaskAndSave { context in
///     guard let note = try reference.resolve(in: context) else { return }
///     …
/// }
/// ```
///
/// Typed by the entity it was taken from: a sub-entity's reference resolves to the sub-entity.
public struct DatabaseObjectReference<Object: IdentifiableDatabaseObject>: Sendable, Hashable, Identifiable where Object.ID: Sendable {

    /// The identifier of the object.
    public let id: Object.ID

    /// A reference to the object with the identifier.
    public init(id: Object.ID) {
        self.id = id
    }

    /// A reference to the object. Reads its identifier: call it on the object's queue.
    public init(_ object: Object) {
        self.id = object.id
    }
}

extension IdentifiableDatabaseObject where ID: Sendable {

    /// A `Sendable` reference to the object. Reads its identifier: call it on the object's queue.
    public var reference: DatabaseObjectReference<Self> {
        DatabaseObjectReference(self)
    }
}
