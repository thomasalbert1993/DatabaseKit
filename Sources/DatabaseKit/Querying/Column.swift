import Foundation

/// An attribute in its stored form, or a relationship: its storage key and its storage type, for
/// the code that copies values as stored (a sync recopying the server's value as is) or links
/// objects by key.
///
/// `@Entity` declares one per attribute and relationship in the nested `Columns` type
/// (`Note.Columns.kind: Column<Note, String>`, `Note.Columns.cue: Column<Note, Cue?>`,
/// `Note.Columns.tags: Column<Note, Set<Tag>>`), coded columns included. The queries use `Field`, typed by the domain
/// value instead: a `Column` carries no operator.
///
/// A sub-entity's `Columns` inherits its parent's: `Lens.Columns.name` is the column `Asset`
/// declares, and `\Lens.Columns.Type.name` a key path to it.
///
public struct Column<Root: DatabaseObject, Stored>: Sendable, Hashable {

    /// The storage key of the attribute.
    public let key: String

    /// Creates a column for a key.
    public init(key: String) {
        self.key = key
    }
}

/// The `Columns` of an entity listing every column as a key path into it, the parent's included:
/// `@Entity` conforms the `Columns` of a final entity, the ones a generic API walks.
///
public protocol ColumnListing {

    /// Every column, the parent's included, in declaration order from the root: `[\.name, \.mount]`.
    static var allColumns: [PartialKeyPath<Self.Type>] { get }
}

extension ColumnListing {

    /// The storage key of a column of `allColumns`.
    static func storageKey(of column: PartialKeyPath<Self.Type>) -> String? {
        (Self.self[keyPath: column] as? any StorageKeyed)?.key
    }
}

/// A value naming a storage key, for the code reading a `Column` it holds as `Any`.
protocol StorageKeyed {
    var key: String { get }
}

extension Column: StorageKeyed { }
