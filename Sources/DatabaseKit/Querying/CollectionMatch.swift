import Foundation

/// A condition on a to-many relationship.
///
/// ```swift
/// Folder.fetchOrEmpty(matching: .items(.any(.isDone(false))), in: context)
/// Folder.fetchOrEmpty(matching: .items(.count(.greaterThan(3))), in: context)
/// ```
///
public struct CollectionMatch<Element: DatabaseObject> {

    enum Kind {
        case any(QueryExpression<Element.RootEntity>)
        case none(QueryExpression<Element.RootEntity>)
        case count(Match<Int>)
    }

    let kind: Kind

    /// At least one related object matches the query.
    public static func any(_ query: Element.Query) -> Self {
        .init(kind: .any(query.expression))
    }

    /// No related object matches the query.
    public static func none(_ query: Element.Query) -> Self {
        .init(kind: .none(query.expression))
    }

    /// The number of related objects matches.
    public static func count(_ match: Match<Int>) -> Self {
        .init(kind: .count(match))
    }

    /// The relationship is empty.
    public static var isEmpty: Self {
        .count(.equal(0))
    }

    /// The relationship has at least one object.
    public static var isNotEmpty: Self {
        .count(.greaterThan(0))
    }

    /// The match with its element's query type erased: what the engines render.
    public var erased: CollectionKind {
        switch kind {
            case .any(let expression):
                return .any(expression.node)
            case .none(let expression):
                return .none(expression.node)
            case .count(let match):
                return .count(match.erased)
        }
    }
}
