import SwiftSyntax
import SwiftSyntaxMacros

/// A parsed `@Attribute(…) var name: Type` or `@Relationship(…) var name: Type` declaration, shared
/// by the macros themselves (accessors) and by `@Entity` (storage, queries, fields, assignments).
struct AttributeAnnotation {

    /// Which macro declared the property.
    enum Role {
        case attribute
        case relationship
    }

    /// How a to-many relationship finds its targets (GRDB's own: Core Data reads the model). The
    /// macros require it for a GRDB entity, the annotation itself doesn't.
    enum ToManyKind {
        /// `inverse: \Tag.note`: the targets' to-one, whose column holds the owner's identifier.
        case inverse(target: String, property: String)
        /// `inverseKey: "r_note"`: the targets' column holding the owner's identifier, named.
        case inverseKey(column: String)
        /// `join: "noteTag"`: a join table, its keys when given; `nil` for `join: .derived`, the
        /// table named after the entity and the property by `@Entity`.
        case join(table: String?, ownerKey: String?, targetKey: String?)
    }

    let role: Role
    /// The exposed name, `order`.
    let domainName: String
    /// The exposed type, `Int`.
    let exposedType: TypeSyntax
    /// The storage name given explicitly, `"a_sortOrder"`.
    let explicitStorageName: String?
    /// The stored type given by `storeAs:`, `Int32`.
    let storeAs: TypeSyntax?
    /// The fallback expression, `Kind.note`.
    let defaultValue: ExprSyntax?
    /// The coder given by `coder:`, `ScaleChainCoder`.
    let coder: TypeSyntax?
    /// Whether a setter is generated.
    let isReadWrite: Bool
    /// Whether a to-many relationship reads sorted (`.sorted`).
    let isSorted: Bool
    /// Whether a relationship reads its objects with the zombies removed only (`.unfiltered`).
    let isUnfiltered: Bool
    /// Whether the targets are deleted with the owner (`deleteRule: .cascade`, GRDB's own).
    let isCascade: Bool
    /// Whether an attribute is declared `.opaque`: `@Entity` gives it no equality, sort or field.
    let isOpaque: Bool
    /// The key path a relationship reads through, `\AssetLink.asset`.
    let throughKeyPath: ExprSyntax?
    /// The root of `throughKeyPath`, `AssetLink`: the target the column holds.
    let throughRoot: TypeSyntax?
    /// How a to-many relationship finds its targets.
    let toManyKind: ToManyKind?
    /// The order a to-many relationship reads its targets in, `[.date.descending]`.
    let orderedBy: ExprSyntax?
    /// The documentation of the declaration.
    let docCommentLines: [String]
    /// The access modifier the storage mirrors.
    let accessPrefix: String

    /// The validation failure, when the declaration can't be expanded.
    enum Failure: Error {
        case notAVariable
        case notAVar
        case multipleBindings
        case missingType
        case hasInitializer
        case hasAccessors
        case relationshipType
        case missingStorageName
        case coderWithDefault
        case throughWithoutRoot
        case throughSorted
        case toManyWithoutInverseOrJoin
        case inverseWithoutRoot

        func diagnostic(_ macro: String) -> MacroDiagnostic {
            switch self {
            case .notAVariable: MacroDiagnostic("notAVariable", "'@\(macro)' can only be applied to a property")
            case .notAVar: MacroDiagnostic("notAVar", "'@\(macro)' requires 'var': the property becomes computed")
            case .multipleBindings: MacroDiagnostic("multipleBindings", "'@\(macro)' can only be applied to a single property")
            case .missingType: MacroDiagnostic("missingType", "'@\(macro)' requires an explicit type")
            case .hasInitializer: MacroDiagnostic("hasInitializer", "'@\(macro)' property can't have an initial value; use 'default:' for a fallback")
            case .hasAccessors: MacroDiagnostic("hasAccessors", "'@\(macro)' property can't declare accessors")
            case .relationshipType: MacroDiagnostic("relationshipType", "'@Relationship' expects 'Target?' for a to-one relationship or '[Target]' for a to-many one")
            case .missingStorageName: MacroDiagnostic("missingStorageName", "'@\(macro)' needs a storage name, or a prefix on the enclosing '@Entity': the storage can't share the property's name")
            case .coderWithDefault: MacroDiagnostic("coderWithDefault", "'@\(macro)' takes a coder or a default, not both: the coder's decode decides the fallback")
            case .throughWithoutRoot: MacroDiagnostic("throughWithoutRoot", "'@\(macro)' needs the root of the 'through:' key path, '\\Target.property': it types the column")
            case .throughSorted: MacroDiagnostic("throughSorted", "'@\(macro)' can't sort a relationship read 'through:' a key path: sort the exposed values")
            case .toManyWithoutInverseOrJoin: MacroDiagnostic("toManyWithoutInverseOrJoin", "'@Relationship' to many needs how its targets are found: 'inverse: \\Target.owner' (their to-one) or 'join: \"table\"'")
            case .inverseWithoutRoot: MacroDiagnostic("inverseWithoutRoot", "'@\(macro)' needs the root of the 'inverse:' key path, '\\Target.property': it names the targets' column")
            }
        }
    }

    /// Parses a declaration carrying `@Attribute` or `@Relationship`.
    init(_ declaration: some SyntaxProtocol, attribute: AttributeSyntax, role: Role) throws(Failure) {
        guard let variable = declaration.as(VariableDeclSyntax.self) else { throw .notAVariable }
        guard variable.bindingSpecifier.tokenKind == .keyword(.var) else { throw .notAVar }
        guard variable.bindings.count == 1, let binding = variable.bindings.first,
              let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else { throw .multipleBindings }
        guard let type = binding.typeAnnotation?.type else { throw .missingType }
        guard binding.initializer == nil else { throw .hasInitializer }
        guard binding.accessorBlock == nil else { throw .hasAccessors }
        let arguments = attribute.labeledArguments
        self.role = role
        self.domainName = pattern.identifier.text
        self.exposedType = type.trimmed
        // The unlabeled arguments are the order (`.sorted`), the filter (`.unfiltered`) and the
        // storage name of a relationship, the comparability (`.opaque`) and the storage name of an
        // attribute, in that order.
        let unlabeled = (0..<3).compactMap { arguments.argument(labeled: nil, index: $0) }
        self.explicitStorageName = unlabeled.lazy.compactMap(\.stringLiteralValue).first
        self.isSorted = unlabeled.contains { $0.trimmedDescription.hasSuffix(".sorted") }
        self.isUnfiltered = unlabeled.contains { $0.trimmedDescription.hasSuffix(".unfiltered") }
        self.isCascade = arguments.argument(labeled: "deleteRule")?.trimmedDescription.hasSuffix(".cascade") ?? false
        self.isOpaque = unlabeled.contains { $0.trimmedDescription.hasSuffix(".opaque") }
        self.storeAs = arguments.argument(labeled: "storeAs")?.metatypeArgument
        self.defaultValue = arguments.argument(labeled: "default")?.trimmed
        self.coder = arguments.argument(labeled: "coder")?.metatypeArgument
        self.isReadWrite = arguments.argument(labeled: "access")?.trimmedDescription.hasSuffix("readWrite") ?? false
        self.orderedBy = arguments.argument(labeled: "orderedBy")?.trimmed
        self.docCommentLines = variable.docCommentLines
        self.accessPrefix = variable.modifiers.generatedAccessPrefix
        if let through = arguments.argument(labeled: "through") {
            guard let root = through.as(KeyPathExprSyntax.self)?.root else { throw .throughWithoutRoot }
            self.throughKeyPath = through.trimmed
            self.throughRoot = root.trimmed
        }
        else {
            self.throughKeyPath = nil
            self.throughRoot = nil
        }
        if let inverse = arguments.argument(labeled: "inverse") {
            guard let keyPath = inverse.as(KeyPathExprSyntax.self), let root = keyPath.root, let property = inverse.keyPathPropertyName else {
                throw .inverseWithoutRoot
            }
            self.toManyKind = .inverse(target: root.trimmedDescription, property: property)
        }
        else if let inverseKey = arguments.argument(labeled: "inverseKey")?.stringLiteralValue {
            self.toManyKind = .inverseKey(column: inverseKey)
        }
        else if let join = arguments.argument(labeled: "join") {
            // A string literal, `.named("table")`, or `.derived`
            let table: String?
            if let literal = join.stringLiteralValue {
                table = literal
            }
            else if let call = join.as(FunctionCallExprSyntax.self), let literal = call.arguments.first?.expression.stringLiteralValue {
                table = literal
            }
            else {
                table = nil
            }
            self.toManyKind = .join(
                table: table,
                ownerKey: arguments.argument(labeled: "ownerKey")?.stringLiteralValue,
                targetKey: arguments.argument(labeled: "targetKey")?.stringLiteralValue
            )
        }
        else {
            self.toManyKind = nil
        }
        if role == .relationship, type.arrayElementType == nil, type.optionalWrappedType == nil {
            throw .relationshipType
        }
        if coder != nil, defaultValue != nil {
            throw .coderWithDefault
        }
        if throughRoot != nil, isSorted {
            throw .throughSorted
        }
    }

    /// Whether the relationship is a to-many.
    var isToMany: Bool {
        role == .relationship && exposedType.arrayElementType != nil
    }

    /// The target entity of a relationship: the exposed element or wrapped type, or the root of
    /// `through:`.
    var relationshipTarget: String? {
        guard role == .relationship else { return nil }
        if let throughRoot {
            return throughRoot.trimmedDescription
        }
        return (exposedType.arrayElementType ?? exposedType.optionalWrappedType ?? exposedType).trimmedDescription
    }

    /// The type a relationship read `through:` a key path reads its targets as, before their
    /// property: `[AssetLink]` for a to-many, `AssetLink?` for a to-one.
    var throughTargetsType: String? {
        guard let throughRoot else { return nil }
        return exposedType.arrayElementType != nil ? "[\(throughRoot.trimmedDescription)]" : "\(throughRoot.trimmedDescription)?"
    }

    /// The storage name: the explicit one, or the property name behind the entity's prefix (the
    /// property name itself without one, which the macros refuse: the storage is a property of
    /// the class too).
    func storageName(attributePrefix: String, relationshipPrefix: String) -> String {
        if let explicitStorageName {
            return explicitStorageName
        }
        let prefix = role == .attribute ? attributePrefix : relationshipPrefix
        return prefix + domainName
    }

    /// The `@Entity` attribute of the enclosing class, if any.
    func enclosingEntity(in context: some MacroExpansionContext) -> AttributeSyntax? {
        for enclosing in context.lexicalContext {
            if let classDecl = enclosing.as(ClassDeclSyntax.self) {
                return classDecl.attributes.first(named: "Entity")
            }
        }
        return nil
    }

    /// The enclosing class, if any.
    func enclosingClass(in context: some MacroExpansionContext) -> ClassDeclSyntax? {
        for enclosing in context.lexicalContext {
            if let classDecl = enclosing.as(ClassDeclSyntax.self) {
                return classDecl
            }
        }
        return nil
    }

    /// Whether the enclosing class declares its own `Columns`, which `@Entity` then doesn't
    /// generate: it may lack the property's column.
    func enclosingClassDeclaresColumns(in context: some MacroExpansionContext) -> Bool {
        enclosingClass(in: context)?.memberBlock.members.contains {
            $0.decl.asProtocol(NamedDeclSyntax.self)?.name.text == "Columns"
        } ?? false
    }

    /// The storage name, the prefixes read from the `@Entity` of the enclosing class.
    func storageName(in context: some MacroExpansionContext) -> String {
        let arguments = enclosingEntity(in: context)?.labeledArguments ?? []
        return storageName(
            attributePrefix: arguments.argument(labeled: "attributePrefix")?.stringLiteralValue ?? "",
            relationshipPrefix: arguments.argument(labeled: "relationshipPrefix")?.stringLiteralValue ?? ""
        )
    }

    /// The column type of an attribute: `storeAs:`, the coder's `Stored`, the exposed type when
    /// the store keeps it as is, `Exposed.StoredColumn` otherwise. For a relationship, the GRDB
    /// column: `Target.ID?` for a to-one, none for a to-many (`EntityModel` decides per store).
    var storageType: String? {
        switch role {
        case .attribute:
            if let storeAs {
                return storeAs.trimmedDescription
            }
            if let coder {
                return "\(coder.trimmedDescription).Stored"
            }
            // A non-optional collection gets an optional column, read empty for `nil`: a row
            // written without it can't trap, and the declaration needs no `?`.
            if exposedType.optionalWrappedType == nil, exposedType.isCollection {
                return Self.inferredStorageType(of: exposedType) + "?"
            }
            return Self.inferredStorageType(of: exposedType)
        case .relationship:
            if isToMany {
                return nil
            }
            // The column holds the target's identifier, the root's when read through a key path.
            return "\(relationshipTarget ?? "").ID?"
        }
    }

    /// The names of the types SQLite stores as they are. `TimeInterval` and `CGFloat` are
    /// aliases the macro can't see through, so they're listed by name.
    private static let plainStorageTypes: Set<String> = [
        "String", "Bool", "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32",
        "UInt64", "Double", "Float", "CGFloat", "TimeInterval", "Date", "Data", "UUID", "URL", "Decimal",
        "Any", "AnyObject"
    ]

    /// The column type of an attribute declared without `storeAs:`. The macro only sees syntax:
    /// for a type SQLite can't store as is, it names `StoredColumn`, which the compiler
    /// resolves to the raw value of a `RawRepresentable`, the storage of a `StorageConvertible`,
    /// or the type's own alias.
    static func inferredStorageType(of type: TypeSyntax) -> String {
        if let wrapped = type.optionalWrappedType {
            let column = inferredStorageType(of: wrapped)
            // The wrapped type decides the optional column: a `NilStorageConvertible` stores its
            // absence as a value, in a non-optional one.
            guard column.hasSuffix(".StoredColumn") else { return column + "?" }
            return column.dropLast("StoredColumn".count) + "OptionalStoredColumn"
        }
        // A collection takes its element's column: `[Tag]` is stored as `[Tag.StoredColumn]`, a
        // collection of plain values as it is. Dictionaries are stored as they are.
        if let element = type.arrayElementType {
            return "[\(inferredStorageType(of: element))]"
        }
        if let element = type.setElementType {
            return "Set<\(inferredStorageType(of: element))>"
        }
        if type.is(DictionaryTypeSyntax.self) {
            return type.trimmedDescription
        }
        let name: String
        if let member = type.as(MemberTypeSyntax.self) {
            name = member.name.text
        } else if let identifier = type.as(IdentifierTypeSyntax.self) {
            name = identifier.name.text
        } else {
            return type.trimmedDescription
        }
        if plainStorageTypes.contains(name) || name.hasPrefix("NS") {
            return type.trimmedDescription
        }
        return "\(type.trimmedDescription).StoredColumn"
    }
}
