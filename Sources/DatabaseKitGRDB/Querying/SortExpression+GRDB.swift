import Foundation
import GRDB

extension SortExpression {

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
