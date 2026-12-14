import Foundation
import GRDB

/// The default of a column declared without `default:`, what a new object's record starts with:
/// the generated records call it with their column's type.
public func columnDefault<T: ColumnDefaultProviding>() -> T {
    T.columnDefault
}

/// The conversions the generated `setStorageValue(_:forKey:)` applies to a value given as `Any?`
/// — an assignment's stored value, a batch row's — before it lands in a typed column.
public enum StorageValues {

    /// The value as the column's type: the value itself when it is one, a number converted to
    /// the column's width, the current value when it can't be converted.
    @inlinable
    public static func convert<T>(_ value: Any?, like current: T) -> T {
        guard let value, !(value is NSNull) else {
            return current
        }
        if let typed = value as? T {
            return typed
        }
        if let converted = convertedNumber(value, to: T.self) as? T {
            return converted
        }
        if let convertible = value as? any DatabaseValueConvertible, let typed = convertible.databaseValue as? T {
            return typed
        }
        return current
    }

    /// The value as an optional column's type: `nil` for a missing value, the value converted
    /// otherwise.
    @inlinable
    public static func convert<T: ExpressibleByNilLiteral>(_ value: Any?, like current: T) -> T {
        guard let value, !(value is NSNull) else {
            return nil
        }
        if let typed = value as? T {
            return typed
        }
        if let wrapped = (T.self as? any OptionalValue.Type)?.wrappedType {
            if let converted = convertedNumber(value, to: wrapped), let typed = Optional(converted) as? T {
                return typed
            }
        }
        return current
    }

    /// The identifier a relationship column takes from a value: an entity's, or the value as an
    /// identifier.
    @inlinable
    public static func identifier<ID>(of value: Any?, like current: ID?) -> ID? {
        guard let value, !(value is NSNull) else {
            return nil
        }
        if let entity = value as? any IdentifiableDatabaseObject {
            return entity.id as? ID
        }
        return value as? ID
    }

    /// The entities a to-many assignment carries.
    @inlinable
    public static func entities<T: DatabaseEntity & IdentifiableDatabaseObject>(_ value: Any?) -> [T] {
        if let array = value as? [T] {
            return array
        }
        if let set = value as? Set<T> {
            return Array(set)
        }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? T }
        }
        if let set = value as? Set<AnyHashable> {
            return set.compactMap { $0.base as? T }
        }
        return []
    }

    /// A number converted to another numeric type, `nil` for a value that isn't a number.
    @usableFromInline
    static func convertedNumber(_ value: Any, to type: Any.Type) -> Any? {
        switch type {
            case is Int.Type: return integer(value).map(Int.init(clamping:))
            case is Int8.Type: return integer(value).map(Int8.init(clamping:))
            case is Int16.Type: return integer(value).map(Int16.init(clamping:))
            case is Int32.Type: return integer(value).map(Int32.init(clamping:))
            case is Int64.Type: return integer(value)
            case is UInt.Type: return integer(value).map(UInt.init(clamping:))
            case is UInt8.Type: return integer(value).map(UInt8.init(clamping:))
            case is UInt16.Type: return integer(value).map(UInt16.init(clamping:))
            case is UInt32.Type: return integer(value).map(UInt32.init(clamping:))
            case is UInt64.Type: return integer(value).map(UInt64.init(clamping:))
            case is Double.Type: return floating(value)
            case is Float.Type: return floating(value).map { Float($0) }
            case is Bool.Type: return integer(value).map { $0 != 0 }
            default: return nil
        }
    }

    private static func integer(_ value: Any) -> Int64? {
        if let integer = value as? any BinaryInteger {
            return Int64(clamping: integer)
        }
        if let floating = value as? any BinaryFloatingPoint {
            return Int64(Double(floating))
        }
        if let bool = value as? Bool {
            return bool ? 1 : 0
        }
        return nil
    }

    private static func floating(_ value: Any) -> Double? {
        if let floating = value as? any BinaryFloatingPoint {
            return Double(floating)
        }
        if let integer = value as? any BinaryInteger {
            return Double(integer)
        }
        return nil
    }
}
