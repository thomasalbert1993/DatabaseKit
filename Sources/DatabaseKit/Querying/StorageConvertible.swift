import Foundation

/// A value stored in Core Data under another representation — a struct kept as a string, a
/// composite encoded as text.
///
/// `RawRepresentable` types need no conformance: enums stored by their raw value already fit.
/// Other types declare how they round-trip:
///
/// ```swift
/// struct BarBeatPosition: StorageConvertible {
///     var storage: String { "\(bar)-\(beat)" }
///     static func decoded(from storage: String) -> BarBeatPosition? { … }
/// }
/// ```
///
/// Decoding is a static function rather than an initializer, so that a class can return a shared
/// instance; it provides `init?(storage:)`. A `StorageConvertible` is read back with
/// `decoded(from:)`, a `RawRepresentable` with `fromStorage(_:)`, and both are compared in
/// predicates through their storage value.
///
public protocol StorageConvertible {

    /// The stored representation.
    associatedtype Storage

    /// Decodes a value from its stored representation, `nil` when it doesn't parse.
    static func decoded(from storage: Storage) -> Self?

    /// The stored representation of the value.
    var storage: Storage { get }
}

extension StorageConvertible {

    /// The Core Data column type of an `@Attribute` declared without `storeAs:`: the storage.
    public typealias StoredColumn = Storage

    /// The column type of an optional `@Attribute` declared without `storeAs:`: the optional
    /// storage. A `NilStorageConvertible` declares its own, the non-optional storage.
    public typealias OptionalStoredColumn = Storage?

    /// Decodes a value from its stored representation, `nil` when it doesn't parse.
    public init?(storage: Storage) {
        guard let value = Self.decoded(from: storage) else {
            return nil
        }
        self = value
    }
}

extension RawRepresentable {

    /// The Core Data column type of an `@Attribute` declared without `storeAs:`: the raw value.
    /// A type declares its own `StoredColumn` to store in another width (an `Int` raw value in an
    /// `Int32` column), or to choose when it is also `StorageConvertible` under another type.
    public typealias StoredColumn = RawValue

    /// The column type of an optional `@Attribute` declared without `storeAs:`: the optional raw
    /// value.
    public typealias OptionalStoredColumn = RawValue?

    /// Decodes a value from its raw value.
    public static func fromStorage(_ storage: RawValue) -> Self? {
        Self(rawValue: storage)
    }
}

/// A `StorageConvertible` with an empty value, read for a missing (`nil`) or unreadable storage —
/// a payload over an optional column, exposed non-optional without a `default:`.
///
/// ```swift
/// extension Annotations: EmptyStorageConvertible {
///     typealias StoredColumn = Data?            // the column is optional
///     init() { … }                              // the empty payload
///     static func decoded(from storage: Data) -> Annotations? { … }
///     var storage: Data { … }
/// }
///
/// @Attribute var annotations: Annotations       // @NSManaged var a_annotations: Data?
/// ```
///
/// The alias has to be declared by the type: one provided by this protocol would be ambiguous
/// with the one `StorageConvertible` provides.
///
public protocol EmptyStorageConvertible: StorageConvertible {

    /// The empty value.
    init()
}

/// A `StorageConvertible` that reads any storage — an unknown value decoded as a placeholder —
/// exposed non-optional over a non-optional column without a `default:`.
///
/// ```swift
/// extension Department: InfallibleStorageConvertible {
///     static func decoded(from storage: String) -> Department { … }   // a placeholder for an unknown key
///     var storage: String { key }
/// }
///
/// @Attribute var department: Department          // @NSManaged var a_department: String
/// ```
///
/// Its non-optional `decoded(from:)` provides `StorageConvertible`'s optional one.
///
public protocol InfallibleStorageConvertible: StorageConvertible {

    /// Decodes a value from any stored representation.
    static func decoded(from storage: Storage) -> Self
}

extension InfallibleStorageConvertible {

    public static func decoded(from storage: Storage) -> Self? {
        decoded(from: storage) as Self
    }
}

/// A `StorageConvertible` whose absence is stored as a value rather than as `nil`: an integer
/// code with `0` for none, in a non-optional scalar column.
///
/// ```swift
/// extension TimeSignature: NilStorageConvertible {
///     static var nilStorage: Int32 { 0 }
///     typealias OptionalStoredColumn = Int32
///     …
/// }
///
/// @Attribute var timeSignature: TimeSignature?     // @NSManaged var a_timeSignature: Int32
/// ```
///
/// Writing `nil` stores `nilStorage`, and `isNil`, `isNotNil` and comparisons with `nil` match
/// it. The alias has to be declared by the type: one provided by this protocol would be
/// ambiguous with the one `StorageConvertible` provides.
///
public protocol NilStorageConvertible: StorageConvertible {

    /// The storage of a missing value.
    static var nilStorage: Storage { get }
}

/// The storage of `nil` for an optional of `type`: the `nilStorage` of a `NilStorageConvertible`
/// wrapped type, `nil` otherwise.
package func nilStorage(forOptional type: Any.Type) -> Any? {
    guard let optional = type as? any OptionalValue.Type,
          let convertible = optional.wrappedType as? any NilStorageConvertible.Type else {
        return nil
    }
    return convertible.anyNilStorage
}

extension NilStorageConvertible {

    /// `nilStorage`, type-erased.
    static var anyNilStorage: Any {
        nilStorage
    }
}

/// An optional, seen through a protocol so that `Match` can offer `isNil` and the wrapped type's
/// comparisons on optional attributes.
public protocol OptionalValue {

    /// The wrapped type.
    associatedtype Wrapped

    /// The wrapped value, if any.
    var wrappedValue: Wrapped? { get }

    /// The wrapped type.
    static var wrappedType: Any.Type { get }
}

extension Optional: OptionalValue {

    public var wrappedValue: Wrapped? {
        self
    }

    public static var wrappedType: Any.Type {
        Wrapped.self
    }
}

/// The value a predicate compares against for a given Swift value: the storage of a
/// `StorageConvertible`, the raw value of a `RawRepresentable`, the unwrapped optional, the value
/// itself otherwise. `nil` stands for a missing value — but the `nilStorage` of a
/// `NilStorageConvertible`.
package func storageValue(of value: Any) -> Any? {
    if let optional = value as? any OptionalValue {
        guard let wrapped = optional.wrappedValue else { return nilStorage(forOptional: type(of: value)) }
        return storageValue(of: wrapped)
    }
    if value is any DatabaseObject {
        return value
    }
    if let convertible = value as? any StorageConvertible {
        return storageValue(of: convertible.storage)
    }
    // A collection of enums or composites is stored element by element. A string is a
    // collection too, of characters: it is a value.
    if !(value is String) {
        if let set = value as? Set<AnyHashable> {
            return Set(set.compactMap { storageValue(of: $0.base) as? AnyHashable })
        }
        if let array = value as? [Any] {
            return array.compactMap { storageValue(of: $0) }
        }
    }
    if let representable = value as? any RawRepresentable {
        return storageValue(of: representable.rawValue)
    }
    return value
}
