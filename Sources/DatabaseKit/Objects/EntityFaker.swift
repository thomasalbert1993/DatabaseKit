import Foundation

/// The values of the columns of a fake object, the root of the `Faker` that `@Entity` generates
/// for every entity: one method per column, taking the column's type, evaluated by
/// `fake(id:_:in:)` only for a column its assignments leave out.
///
/// A sub-entity's `Faker` inherits its parent's, and its methods return `Self`: a parent's column
/// set on a sub-entity's faker keeps it the sub-entity's, `Lens.Faker().name("…").mount("PL")`.
///
open class EntityFaker {

    /// The values set, by storage key, in the order they were first set.
    public private(set) var valueProviders: [(storageKey: String, value: () throws -> Any?)] = []

    public init() {}

    /// Sets the value of a column in its stored form, replacing the one set before.
    ///
    /// - Parameters:
    ///   - storageKey: The storage key of the column.
    ///   - value: The stored value, evaluated by `fake(id:_:in:)`.
    public func provide(_ storageKey: String, _ value: @escaping () throws -> Any?) {
        if let index = valueProviders.firstIndex(where: { $0.storageKey == storageKey }) {
            valueProviders[index].value = value
        }
        else {
            valueProviders.append((storageKey, value))
        }
    }
}
