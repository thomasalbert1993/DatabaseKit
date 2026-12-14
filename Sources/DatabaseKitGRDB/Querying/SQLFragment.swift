import Foundation
import GRDB

/// A piece of SQL with its arguments, the unit every query renders to.
///
/// Identifiers are inlined, quoted (they come from code, never from input); constants always go
/// through `?` arguments so that SQLite binds and converts them.
public struct SQLFragment: Sendable {

    /// The SQL, with `?` placeholders.
    public var sql: String

    /// The arguments, one per placeholder.
    public var arguments: StatementArguments

    /// Creates a fragment.
    public init(_ sql: String, _ arguments: StatementArguments = StatementArguments()) {
        self.sql = sql
        self.arguments = arguments
    }

    /// Joins fragments with a boolean operator, each one parenthesized.
    static func joined(_ fragments: [SQLFragment], by operator: String) -> SQLFragment {
        var arguments = StatementArguments()
        for fragment in fragments {
            arguments += fragment.arguments
        }
        return SQLFragment(fragments.map { "(\($0.sql))" }.joined(separator: " \(`operator`) "), arguments)
    }

    /// The constant placed in a fragment: `?` with the value as argument, or `NULL` inline.
    static func constant(_ value: Any?) -> (sql: String, arguments: StatementArguments) {
        let databaseValue = DatabaseValue.storage(value)
        guard !databaseValue.isNull else { return ("NULL", []) }
        return ("?", [databaseValue])
    }

    /// Matches every row.
    static let `true` = SQLFragment("1")

    /// Matches no row.
    static let `false` = SQLFragment("0")
}

extension DatabaseValue {

    /// The database value of a stored value, as the records write it: a date as seconds since 1970,
    /// a collection as JSON, an entity as its identifier, a `DatabaseValueConvertible` as itself.
    static func storage(_ value: Any?) -> DatabaseValue {
        guard let value = storageValue(of: value as Any) else {
            return .null
        }
        if let date = value as? Date {
            return date.timeIntervalSince1970.databaseValue
        }
        if let entity = value as? any IdentifiableDatabaseObject {
            return storage(entity.id)
        }
        if let convertible = value as? any DatabaseValueConvertible {
            return convertible.databaseValue
        }
        if let encodable = value as? any Encodable {
            // A collection or a composite, stored as the records store them: JSON
            if let data = try? Self.jsonEncoder.encode(encodable), let text = String(data: data, encoding: .utf8) {
                return text.databaseValue
            }
        }
        if let array = value as? [Any] {
            return jsonText(array)
        }
        if let dictionary = value as? [String: Any] {
            return jsonText(dictionary)
        }
        return .null
    }

    /// The JSON encoder the records use for their collections: sorted keys, slashes kept.
    static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static func jsonText(_ object: Any) -> DatabaseValue {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return .null
        }
        return text.databaseValue
    }
}
