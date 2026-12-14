import Foundation

/// An entity told when one of its domain accessors is read, before the value is: a placeholder
/// refreshing itself when a field it hasn't loaded yet is read.
///
/// The accessors declared with `@Attribute` and `@Relationship`, and the ones `@Entity`
/// generates, call it with the key path of their column in the entity's `Columns`, its root
/// inferred:
///
/// ```swift
/// final class User: …, AccessObserving {
///     @Attribute var firstName: String
///     @Attribute var lastName: String
///
///     func willAccess(_ column: PartialKeyPath<Columns.Type>) {
///         switch column {
///         case \.firstName, \.lastName:
///             if isPlaceholder { refresh() }
///         default:
///             break
///         }
///     }
/// }
/// ```
///
/// The call is picked at compile time from the type the accessor is declared in: an entity that
/// doesn't conform pays nothing. The columns of a sub-entity are its own `Columns`, not the
/// root's the requirement takes, so a sub-entity's accessors don't reach a hook its parent
/// declares. Reads through `stored`, the queries and the setters aren't observed.
///
public protocol AccessObserving: DatabaseObject {

    /// Called before an accessor reads its column, on the object's context queue.
    ///
    /// - Parameter column: The column read: `\.firstName`.
    func willAccess(_ column: PartialKeyPath<Columns.Type>)
}
