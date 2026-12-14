import Foundation
import GRDB

/// The base class of every entity: one object per row in a context, tracked by the context's graph
/// (inserted, changed, deleted), written when the context saves.
///
/// An entity is the GRDB counterpart of a managed object: it belongs to the context that loaded
/// or inserted it, reads its columns from a record the `@Entity` macro declares, and resolves its
/// relationships through the graph. Once the context's work returned, the object is a zombie
/// (`isZombie`): its accessors trap.
///
/// Subclasses are declared with `@Entity`, which writes the storage and the members the graph
/// calls; the requirements below are overridden by the generated code, class by class.
open class DatabaseEntity: Hashable {

    /// Whether the object was inserted in this context and not written yet.
    public internal(set) var isInserted: Bool

    /// Whether the object changed since it was loaded or last written.
    public internal(set) var isDirty = false

    /// Whether the object was deleted in this context.
    public internal(set) var isDeleted = false

    /// The graph of the context the object belongs to.
    public let graph: EntityGraph

    /// The identity of the object in its graph: its identifier as a database value, set when it
    /// is registered.
    var identityKey: DatabaseValue = .null

    /// Creates an object in a graph. The generated initializers of `@Entity` call it.
    ///
    /// - Parameter graph: The graph of the context.
    /// - Parameter isInserted: Whether the object is new (`true`) or loaded from a row (`false`).
    public init(
        graph: EntityGraph,
        isInserted: Bool
    ) {
        self.graph = graph
        self.isInserted = isInserted
    }

    /// Marks the object changed: written when the context saves. The generated storage calls it
    /// when a column is set.
    public final func markDirty() {
        isDirty = true
        graph.noteChange(of: self)
    }


    //--------------------
    // MARK: Storage hooks
    //--------------------

    /// Writes the object's columns by name, the parent's first. Overridden by the generated code
    /// of every `@Entity` class of the hierarchy.
    open func encodeStorage(into values: inout [String: DatabaseValue]) throws {
    }

    /// Whether a column's value differs from the loaded one, at any level of the hierarchy.
    /// Overridden by the generated code.
    open var hasStorageChanges: Bool {
        false
    }

    /// Notes the columns written: the loaded values are the current ones. Overridden by the
    /// generated code.
    open func didSaveStorage() {
    }

    /// The stored value of a column, by storage key, at any level of the hierarchy: the read side
    /// of `update(with:)`. Overridden by the generated code; `nil` for an unknown key.
    open func storageValue(forKey key: String) -> Any? {
        nil
    }

    /// Sets the stored value of a column, by storage key, at any level of the hierarchy: what
    /// `update(with:)` writes. Overridden by the generated code.
    ///
    /// - Returns: Whether the key was one of the object's.
    @discardableResult
    open func setStorageValue(_ value: Any?, forKey key: String) -> Bool {
        false
    }

    /// Deletes what goes with the object when it is deleted. Does nothing by default.
    open func cascadeDeletion() {
    }


    //-----------------
    // MARK: Hashable
    //-----------------

    /// Equal when the same object, or two objects of the same type with the same identity.
    public static func == (lhs: DatabaseEntity, rhs: DatabaseEntity) -> Bool {
        lhs === rhs || (type(of: lhs) == type(of: rhs) && lhs.identityKey == rhs.identityKey)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(identityKey)
    }
}
