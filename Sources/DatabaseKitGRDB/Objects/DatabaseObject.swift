import Foundation
import GRDB

/// An entity managed by a `Database`: a class inheriting from `DatabaseEntity`, declared with
/// `@Entity`, which generates its storage and its typed `Query`, `Sort` and assignments.
///
/// What the protocol requires is the schema the entity belongs to, the typed query and sort types
/// its fetches are expressed with, and the table it is stored in. Every entity carries an
/// identifier (`id`, the row's primary key): GRDB rows are addressed by it, so the context's graph
/// is too. `IdentifiableDatabaseObject` names the same thing, kept for the code written against
/// AmphoraKit.
///
public protocol DatabaseObject: DatabaseEntity, Identifiable where ID: DatabaseValueConvertible & Hashable & Sendable {

    /// The schema the entity belongs to. Every helper takes a `DatabaseContext<Schema>`.
    associatedtype Schema: DatabaseSchema

    /// The entity at the root of the entity's hierarchy, which the conformance — and so `Query`,
    /// `Sort` and the assignments — belongs to: the entity itself, unless it inherits from
    /// another entity. A non-final class can conform to the protocol because its requirements are
    /// tied to the root rather than to `Self`, which a subclass would not equal.
    associatedtype RootEntity: DatabaseObject = Self where RootEntity.ID == ID

    /// The typed predicate of the entity, resolved by implicit member: `.name("x")`, `.score(.greaterThan(2))`.
    associatedtype Query: DatabaseQuery where Query.Root == RootEntity

    /// The typed sort descriptor of the entity: `.name`, `.createdAt.descending`.
    associatedtype Sort: DatabaseSort where Sort.Root == RootEntity

    /// The typed attribute values of the entity, for batch requests too: `.name("x")`, `.order(3)`.
    /// `@Entity` generates it; entities without it write values by key.
    associatedtype AttributeAssignment: EntityAttributeAssignment = UntypedAttributeAssignment<Self> where AttributeAssignment.Root == RootEntity

    /// The typed values of the entity written on one object, attributes and relationships:
    /// `.name("x")`, `.reel(reel)`. `@Entity` generates it.
    associatedtype Assignment: EntityAssignment = UntypedAssignment<Self> where Assignment.Root == RootEntity

    /// The attributes and relationships of the entity in their stored form, one `Column` per
    /// member: `Note.Columns.text`. `@Entity` generates it; the generic APIs take key paths into it
    /// (`\.text`), their root inferred.
    associatedtype Columns = NoColumns

    /// The column storing the identifier, `"id"` by default. `@Entity` generates it from the `id`
    /// attribute's storage name.
    static var idKey: String { get }

    /// The table the entity's rows are stored in: the root's, by convention the root's class name.
    static var tableName: String { get }

    /// The column telling the entities of a hierarchy apart (`@Entity(typeColumn:)` on the root),
    /// `nil` for an entity without sub-entities.
    static var typeColumn: String? { get }

    /// The value of `typeColumn` for the entity's rows, the class name by default.
    static var typeValue: String { get }

    /// The parent entity of a sub-entity, `nil` for a root.
    static var parentEntityType: (any DatabaseObject.Type)? { get }

    /// Whether the entity is abstract: only its sub-entities have objects.
    static var isAbstract: Bool { get }

    /// The columns the class declares itself, its parent's apart, for the schema.
    static var ownColumnDefinitions: [ColumnDefinition] { get }

    /// The join tables of the class's many-to-many relationships, for the schema.
    static var joinTableDefinitions: [JoinTableDefinition] { get }

    /// Wraps a row read from the table: the record of every class of the hierarchy decoded.
    init(row: Row, graph: EntityGraph) throws

    /// A new object with every column at its default, to be inserted.
    init(graph: EntityGraph)

    /// Called after the object's values were rewritten in bulk (`update(with:)`), so that
    /// derived caches can be dropped. Does nothing by default.
    func didUpdate()

    /// Called once a new object was inserted by `create(id:in:)` or `fetchOrCreate(id:in:)`, its
    /// identifier set. Does nothing by default.
    func didCreate()
}

extension DatabaseObject {

    public static var idKey: String { "id" }

    public static var typeColumn: String? { nil }

    /// The class name, by default.
    public static var typeValue: String {
        String(describing: self)
    }

    public static var parentEntityType: (any DatabaseObject.Type)? { nil }

    public static var isAbstract: Bool { false }

    public static var joinTableDefinitions: [JoinTableDefinition] { [] }

    public func didUpdate() { }

    public func didCreate() { }

    /// The entity name: the class name, as Core Data's convention.
    public static var entityName: String {
        // `self`, the dynamic type: called through a metatype (`let type: Entry.Type = GearEntry.self`),
        // `Self` is the static one and would name the parent entity.
        String(describing: self)
    }

    /// The root entity type, type-erased.
    public static var rootEntityType: any DatabaseObject.Type {
        RootEntity.self
    }

    /// Whether the entity is abstract in the context's schema: only its sub-entities have objects.
    public static func isAbstract(in context: DatabaseContext<Schema>) -> Bool {
        isAbstract
    }

    /// The object's identifier as a database value.
    var databaseIdentity: DatabaseValue {
        id.databaseValue
    }
}

/// The `Columns` of an entity that declares none.
public enum NoColumns { }
