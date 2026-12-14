import SwiftSyntax
import SwiftSyntaxMacros

/// A parsed `@Attribute(…) var name: Type` or `@Relationship(…) var name: Type` declaration, shared
/// by the macros themselves (storage + accessors) and by `@Entity` (queries, fields, assignments).
struct AttributeAnnotation {

    /// Which macro declared the property.
    enum Role {
        case attribute
        case relationship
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

    /// Whether an attribute is declared `.opaque`: `@Entity` gives it no equality, sort or field.
    let isOpaque: Bool

    /// The key path a relationship reads through, `\AssetLink.asset`.
    let throughKeyPath: ExprSyntax?

    /// The root of `throughKeyPath`, `AssetLink`: the target the column holds.
    let throughRoot: TypeSyntax?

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
        self.isOpaque = unlabeled.contains { $0.trimmedDescription.hasSuffix(".opaque") }
        self.storeAs = arguments.argument(labeled: "storeAs")?.metatypeArgument
        self.defaultValue = arguments.argument(labeled: "default")?.trimmed
        self.coder = arguments.argument(labeled: "coder")?.metatypeArgument
        self.isReadWrite = arguments.argument(labeled: "access")?.trimmedDescription.hasSuffix("readWrite") ?? false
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

    /// The type a relationship read `through:` a key path reads its targets as, before their
    /// property: `[AssetLink]` for a to-many, `AssetLink?` for a to-one.
    var throughTargetsType: String? {
        guard let throughRoot else { return nil }
        return exposedType.arrayElementType != nil ? "[\(throughRoot.trimmedDescription)]" : "\(throughRoot.trimmedDescription)?"
    }

    /// The storage name: the explicit one, or the property name behind the entity's prefix.
    func storageName(attributePrefix: String, relationshipPrefix: String) -> String? {
        if let explicitStorageName {
            return explicitStorageName
        }
        let prefix = role == .attribute ? attributePrefix : relationshipPrefix
        return prefix.isEmpty ? nil : prefix + domainName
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

    /// Whether the enclosing class declares its own `Columns`, which `@Entity` then doesn't
    /// generate: it may lack the property's column.
    func enclosingClassDeclaresColumns(in context: some MacroExpansionContext) -> Bool {
        for enclosing in context.lexicalContext {
            if let classDecl = enclosing.as(ClassDeclSyntax.self) {
                return classDecl.memberBlock.members.contains {
                    $0.decl.asProtocol(NamedDeclSyntax.self)?.name.text == "Columns"
                }
            }
        }
        return false
    }

    /// The storage name, the prefixes read from the `@Entity` of the enclosing class.
    func storageName(in context: some MacroExpansionContext) -> String? {
        let arguments = enclosingEntity(in: context)?.labeledArguments ?? []
        return storageName(
            attributePrefix: arguments.argument(labeled: "attributePrefix")?.stringLiteralValue ?? "",
            relationshipPrefix: arguments.argument(labeled: "relationshipPrefix")?.stringLiteralValue ?? ""
        )
    }

    /// The type of the `@NSManaged` storage: `storeAs:`, the coder's `Stored`, the exposed type
    /// when Core Data stores it as is, `Exposed.StoredColumn` otherwise, `Set<Target>` for a
    /// to-many.
    var storageType: String {
        switch role {
        case .attribute:
            if let storeAs {
                return storeAs.trimmedDescription
            }
            if let coder {
                return "\(coder.trimmedDescription).Stored"
            }
            // A non-optional collection gets an optional column, read empty for `nil`: a row
            // written without it (a batch insert) can't trap, and the declaration needs no `?`.
            if exposedType.optionalWrappedType == nil, exposedType.isCollection {
                return Self.inferredStorageType(of: exposedType) + "?"
            }
            return Self.inferredStorageType(of: exposedType)
        case .relationship:
            // Read through a key path, the column holds its root.
            if let throughRoot {
                return exposedType.arrayElementType != nil ? "Set<\(throughRoot.trimmedDescription)>" : "\(throughRoot.trimmedDescription)?"
            }
            if let element = exposedType.arrayElementType {
                return "Set<\(element.trimmedDescription)>"
            }
            return exposedType.trimmedDescription
        }
    }

    /// The names of the types Core Data stores as they are. `TimeInterval` and `CGFloat` are
    /// aliases the macro can't see through, so they're listed by name.
    private static let plainStorageTypes: Set<String> = [
        "String", "Bool", "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32",
        "UInt64", "Double", "Float", "CGFloat", "TimeInterval", "Date", "Data", "UUID", "URL", "Decimal",
        "Any", "AnyObject"
    ]

    /// The column type of an attribute declared without `storeAs:`. The macro only sees syntax:
    /// for a type Core Data can't store as is, it names `StoredColumn`, which the compiler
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
