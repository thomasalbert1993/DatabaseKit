import Foundation
import GRDB

/// A sort descriptor over an entity.
public struct SortExpression<Root>: Sendable, Hashable {

    /// How strings compare.
    public enum StringComparison: Sendable, Hashable {
        /// SQLite's binary comparison, the default.
        case standard
        /// The case folded (`COLLATE NOCASE`).
        case caseInsensitive
        /// As the Finder sorts names (GRDB's `localizedStandardCompare` collation).
        case localizedStandard
    }

    /// The attribute key.
    public let key: String

    /// Whether the order is ascending.
    public let ascending: Bool

    /// The string comparison, for text attributes.
    public let stringComparison: StringComparison

    public init(key: String, ascending: Bool = true, stringComparison: StringComparison = .standard) {
        self.key = key
        self.ascending = ascending
        self.stringComparison = stringComparison
    }

    /// The `ORDER BY` term, the column qualified by a prefix (`"note".`) when given.
    public func sql(prefix: String) -> String {
        var term = prefix + key.quotedDatabaseIdentifier
        switch stringComparison {
            case .standard: break
            case .caseInsensitive: term += " COLLATE NOCASE"
            case .localizedStandard: term += " COLLATE \(DatabaseCollation.localizedStandardCompare.name)"
        }
        return term + (ascending ? " ASC" : " DESC")
    }
}
