#if canImport(CoreData)
import CoreData

extension PredicateFragment: RawCondition {
}

extension TextOptions {

    /// The `[cd]` modifier the options render to, empty for none.
    var predicateModifier: String {
        var letters = ""
        if contains(.caseInsensitive) { letters += "c" }
        if contains(.diacriticInsensitive) { letters += "d" }
        return letters.isEmpty ? "" : "[\(letters)]"
    }
}

extension MatchKind {

    /// The predicate fragment for the attribute stored under `key`.
    func fragment(forKey key: String) -> PredicateFragment {
        switch self {
            case .compare(let comparison, let value):
                let constant = PredicateFragment.constant(value)
                return PredicateFragment("\(key) \(comparison.rawValue) \(constant.format)", constant.arguments)
            case .between(let lower, let upper):
                // The aggregate form: the SQLite store can't read a `BETWEEN %@` given an array
                // (it throws while generating the SQL), only memory evaluation could.
                return PredicateFragment("\(key) BETWEEN {%@, %@}", [lower ?? NSNull(), upper ?? NSNull()])
            case .membership(let values, let negated):
                let list = values.map { $0 ?? NSNull() }
                return PredicateFragment("\(negated ? "NOT " : "")\(key) IN %@", [list])
            case .text(let textOperator, let text, let options):
                return PredicateFragment("\(key) \(textOperator.rawValue)\(options.predicateModifier) %@", [text])
            case .null(let isNil, let nilStorage):
                // A type storing its absence as a value is missing when the column holds it.
                if let nilStorage {
                    let constant = PredicateFragment.constant(nilStorage)
                    return PredicateFragment("\(key) \(isNil ? "==" : "!=") \(constant.format)", constant.arguments)
                }
                return PredicateFragment("\(key) \(isNil ? "==" : "!=") nil")
        }
    }
}

extension SoftDeletion {

    /// The condition matching the objects not marked deleted. Spelled out for a flag: SQLite
    /// reads `flag != YES` as unknown for a missing flag, and would leave those objects out.
    func liveFragment(forKey key: String) -> PredicateFragment {
        switch self {
            case .flag:
                return PredicateFragment("(%K == nil OR %K == NO)", [key, key])
            case .date:
                return PredicateFragment("%K == nil", [key])
        }
    }

    /// The condition matching the objects marked deleted.
    func deletedFragment(forKey key: String) -> PredicateFragment {
        switch self {
            case .flag:
                return PredicateFragment("%K == YES", [key])
            case .date:
                return PredicateFragment("%K != nil", [key])
        }
    }
}

extension QueryNode {

    /// The predicate fragment of the node, its keys under a prefix (`folder.` inside a
    /// relationship, `$x.` inside a subquery).
    func fragment(prefix: String) -> PredicateFragment {
        switch self {
            case .leaf(let key, let match):
                return match.fragment(forKey: prefix + key)
            case .relation(let key, _, let inner):
                // The inner keys re-rooted under the relationship: `folder.name == "x"`
                return inner.fragment(prefix: "\(prefix)\(key).")
            case .collection(let key, _, let kind):
                switch kind {
                    case .any(let inner):
                        return subquery(prefix + key, inner, suffix: "> 0")
                    case .none(let inner):
                        return subquery(prefix + key, inner, suffix: "== 0")
                    case .count(let match):
                        return match.fragment(forKey: "\(prefix)\(key).@count")
                }
            case .softDeletion(let key, let deletion, let isDeleted):
                return isDeleted ? deletion.deletedFragment(forKey: prefix + key) : deletion.liveFragment(forKey: prefix + key)
            case .and(let nodes):
                return .joined(nodes.map { $0.fragment(prefix: prefix) }, by: "AND")
            case .or(let nodes):
                return .joined(nodes.map { $0.fragment(prefix: prefix) }, by: "OR")
            case .not(let node):
                let inner = node.fragment(prefix: prefix)
                return PredicateFragment("NOT (\(inner.format))", inner.arguments)
            case .all:
                return PredicateFragment("TRUEPREDICATE")
            case .none:
                return PredicateFragment("FALSEPREDICATE")
            case .raw(let condition):
                precondition(prefix.isEmpty, "A raw predicate cannot be traversed through a relationship (prefix \"\(prefix)\").")
                guard let fragment = condition as? PredicateFragment else {
                    preconditionFailure("A raw condition of another engine can't be rendered as a predicate: \(condition)")
                }
                return fragment
        }
    }

    private func subquery(_ key: String, _ inner: QueryNode, suffix: String) -> PredicateFragment {
        let condition = inner.fragment(prefix: "$x.")
        return PredicateFragment("SUBQUERY(\(key), $x, \(condition.format)).@count \(suffix)", condition.arguments)
    }
}

extension QueryExpression {

    /// A hand-written predicate, for what the typed members can't express. Keys are the caller's
    /// responsibility; the expression cannot be traversed through a relationship.
    public init(unsafeFormat format: String, _ arguments: [Any] = []) {
        self.init(.raw(PredicateFragment(format, arguments)))
    }

    /// Wraps an existing predicate. Same restrictions as `init(unsafeFormat:_:)`.
    public init(unsafePredicate predicate: NSPredicate) {
        self.init(.raw(PredicateFragment(predicate.predicateFormat)))
    }

    /// The resulting predicate.
    public var nsPredicate: NSPredicate {
        fragment(prefix: "").nsPredicate
    }

    /// Whether the object matches, evaluated in memory.
    public func evaluate(with object: Root) -> Bool {
        nsPredicate.evaluate(with: object)
    }

    func fragment(prefix: String) -> PredicateFragment {
        node.fragment(prefix: prefix)
    }
}

extension DatabaseQuery {

    /// A hand-written predicate, for what the typed members can't express.
    public init(unsafeFormat format: String, _ arguments: Any...) {
        self.init(QueryExpression(unsafeFormat: format, arguments))
    }

    /// Wraps an existing predicate.
    public init(unsafePredicate predicate: NSPredicate) {
        self.init(QueryExpression(unsafePredicate: predicate))
    }

    /// The resulting predicate.
    public var nsPredicate: NSPredicate {
        expression.nsPredicate
    }

    /// Whether the object matches, evaluated in memory.
    public func evaluate(with object: Root) -> Bool {
        expression.evaluate(with: object)
    }
}

extension DatabaseSort {

    /// The resulting sort descriptor.
    public var nsSortDescriptor: NSSortDescriptor {
        expression.nsSortDescriptor
    }
}
#endif
