import Foundation

/// What a context is about to save: the objects it inserted, changed and deleted since its last
/// save, each once, in no particular order. Handed to the handlers of
/// `Database.observeWillSave(_:)`, whatever the engine.
///
/// An object is *updated* when its own stored values changed: an attribute, or a to-one
/// relationship. One changed only through a to-many relationship (a target added or removed, the
/// row of the target written) isn't: its own row didn't change. An object inserted then deleted
/// before the save is in none of the lists.
public struct ContextChanges {

    /// The objects inserted.
    public let inserted: [any DatabaseObject]

    /// The objects whose own stored values changed.
    public let updated: [any DatabaseObject]

    /// The objects deleted.
    public let deleted: [any DatabaseObject]

    /// - Parameter inserted: The objects inserted.
    /// - Parameter updated: The objects whose own stored values changed.
    /// - Parameter deleted: The objects deleted.
    public init(
        inserted: [any DatabaseObject],
        updated: [any DatabaseObject],
        deleted: [any DatabaseObject]
    ) {
        self.inserted = inserted
        self.updated = updated
        self.deleted = deleted
    }

    /// Whether nothing changed.
    public var isEmpty: Bool {
        inserted.isEmpty && updated.isEmpty && deleted.isEmpty
    }
}
