import Foundation
import GRDB

/// The columns one `@Entity` class declares, as a value: read from a row, written to a persistence
/// container, compared to tell a change. The macro generates one per class (`Note.Record`), a
/// sub-entity's holding its own columns only, its parent's living in the parent's record.
///
/// Dates are stored as seconds since 1970 (a `REAL`): GRDB's default text keeps the milliseconds
/// only. A date compared in SQL is bound the same way.
public protocol EntityRecord: Codable, Hashable, Sendable, FetchableRecord, EncodableRecord {

    /// The record with every column at its default value: what a new object starts with.
    init()

    /// The columns, for the schema: name, type, nullability, default.
    static var columnDefinitions: [ColumnDefinition] { get }
}

extension EncodableRecord where Self: EntityRecord {
    public static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSince1970
    }
}

extension FetchableRecord where Self: EntityRecord {
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }
}

/// A column of a table, as the schema creates it.
public struct ColumnDefinition: Hashable, Sendable {

    /// The affinity of a column.
    public enum Affinity: String, Hashable, Sendable {
        case text = "TEXT"
        case integer = "INTEGER"
        case real = "REAL"
        case blob = "BLOB"
        case boolean = "BOOLEAN"
        case date = "REAL "
        case any = "ANY"
    }

    /// The column name, the storage key.
    public let name: String

    /// The affinity.
    public let affinity: Affinity

    /// Whether the column accepts `NULL`.
    public let isOptional: Bool

    /// The table a to-one relationship references, `nil` for an attribute.
    public let references: String?

    /// Creates a column definition.
    public init(
        name: String,
        affinity: Affinity,
        isOptional: Bool,
        references: String? = nil
    ) {
        self.name = name
        self.affinity = affinity
        self.isOptional = isOptional
        self.references = references
    }

    /// The affinity of a Swift column type, for the generated code: the stored type's
    /// `columnAffinity`.
    public static func affinity<T: ColumnAffinityDeclaring>(of type: T.Type) -> Affinity {
        T.columnAffinity
    }
}

/// A type that knows the SQLite affinity of the columns storing it. The standard types conform;
/// a `RawRepresentable` or `StorageConvertible` stored type conforms through its storage.
public protocol ColumnAffinityDeclaring {
    /// The affinity of a column holding the type.
    static var columnAffinity: ColumnDefinition.Affinity { get }
    /// Whether a column holding the type accepts `NULL`: `true` for an optional.
    static var columnIsOptional: Bool { get }
}

extension ColumnAffinityDeclaring {
    public static var columnIsOptional: Bool { false }
}

extension Optional: ColumnAffinityDeclaring where Wrapped: ColumnAffinityDeclaring {
    public static var columnAffinity: ColumnDefinition.Affinity { Wrapped.columnAffinity }
    public static var columnIsOptional: Bool { true }
}

extension String: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }
extension Bool: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .boolean } }
extension Int: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension Int8: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension Int16: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension Int32: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension Int64: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension UInt: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension UInt8: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension UInt16: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension UInt32: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension UInt64: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .integer } }
extension Double: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .real } }
extension Float: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .real } }
extension Date: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .real } }
extension Data: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .blob } }
extension UUID: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }
extension URL: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }
extension Decimal: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }
extension Array: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }
extension Set: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }
extension Dictionary: ColumnAffinityDeclaring { public static var columnAffinity: ColumnDefinition.Affinity { .text } }

/// A type with a value for a column declared without `default:`, what a new object's record
/// starts with: the standard types conform (`""`, `0`, `false`, the epoch, empty data).
public protocol ColumnDefaultProviding {
    /// The default value of a column holding the type.
    static var columnDefault: Self { get }
}

extension Optional: ColumnDefaultProviding { public static var columnDefault: Self { nil } }
extension String: ColumnDefaultProviding { public static var columnDefault: Self { "" } }
extension Bool: ColumnDefaultProviding { public static var columnDefault: Self { false } }
extension Int: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Int8: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Int16: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Int32: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Int64: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension UInt: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension UInt8: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension UInt16: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension UInt32: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension UInt64: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Double: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Float: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Date: ColumnDefaultProviding { public static var columnDefault: Self { Date(timeIntervalSince1970: 0) } }
extension Data: ColumnDefaultProviding { public static var columnDefault: Self { Data() } }
extension UUID: ColumnDefaultProviding { public static var columnDefault: Self { UUID() } }
extension Decimal: ColumnDefaultProviding { public static var columnDefault: Self { 0 } }
extension Array: ColumnDefaultProviding { public static var columnDefault: Self { [] } }
extension Set: ColumnDefaultProviding { public static var columnDefault: Self { [] } }
extension Dictionary: ColumnDefaultProviding { public static var columnDefault: Self { [:] } }
