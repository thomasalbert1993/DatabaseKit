#if canImport(CoreData)
import Foundation

extension SortExpression {

    /// The resulting sort descriptor.
    public var nsSortDescriptor: NSSortDescriptor {
        switch stringComparison {
            case .standard:
                return NSSortDescriptor(key: key, ascending: ascending)
            case .caseInsensitive:
                return NSSortDescriptor(key: key, ascending: ascending, selector: #selector(NSString.caseInsensitiveCompare(_:)))
            case .localizedStandard:
                return NSSortDescriptor(key: key, ascending: ascending, selector: #selector(NSString.localizedStandardCompare(_:)))
        }
    }
}
#endif
