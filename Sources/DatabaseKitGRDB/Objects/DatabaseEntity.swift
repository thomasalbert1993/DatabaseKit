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
open class DatabaseEntity: Hashable, CustomStringConvertible {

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

    /// Wraps a row read from the table: the record of every class of the hierarchy decoded.
    /// Overridden by the generated code.
    public required init(row: Row, graph: EntityGraph) throws {
        self.graph = graph
        self.isInserted = false
    }

    /// A new object with every column at its default, to be inserted. Overridden by the generated
    /// code.
    public required init(graph: EntityGraph) {
        self.graph = graph
        self.isInserted = true
    }


    //--------------------
    // MARK: Entity
    //--------------------

    /// The column storing the identifier, `"id"` by default. `@Entity` overrides it with the `id`
    /// attribute's storage name.
    open class var idKey: String { "id" }

    /// The table the entity's rows are stored in: the root's, by convention the root's class name.
    open class var tableName: String { String(describing: self) }

    /// The column telling the entities of a hierarchy apart (`@Entity(typeColumn:)` on the root),
    /// `nil` for an entity without sub-entities.
    open class var typeColumn: String? { nil }

    /// The value of `typeColumn` for the entity's rows, the class name by default.
    open class var typeValue: String { String(describing: self) }

    /// The parent entity of a sub-entity, `nil` for a root.
    open class var parentEntityType: DatabaseEntity.Type? { nil }

    /// Whether the entity is abstract: only its sub-entities have objects.
    open class var isAbstract: Bool { false }

    /// The columns the class declares itself, its parent's apart, for the schema.
    open class var ownColumnDefinitions: [ColumnDefinition] { [] }

    /// The join tables of the class's many-to-many relationships, for the schema.
    open class var joinTableDefinitions: [JoinTableDefinition] { [] }

    /// The to-many relationships of the class, by the storage key of their property (`r_tags`),
    /// the parent's included: what a query on a collection renders through. `@Entity` overrides it.
    open class var toManyRelations: [String: any AnyToManyRelation] { [:] }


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

    /// Reads the object's columns again from its row, at every level of the hierarchy: what the
    /// view context does when a work changed the row. The loaded values become the current ones.
    /// Overridden by the generated code of every `@Entity` class of the hierarchy.
    open func reloadStorage(from row: Row) throws {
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


    //--------------------------------
    // MARK: CustomStringConvertible
    //--------------------------------

    /// The class name and the identity: `Note(id: 42)`. Overridable like a managed object's, so
    /// an entity file shared with Core Data writes one `override var description`.
    open var description: String {
        "\(String(describing: type(of: self)))(id: \(identityKey))"
    }
}
