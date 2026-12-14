import SwiftSyntax
import SwiftSyntaxMacros

/// The storage engine `@Entity(store:)` generates for: what the macros read from the attribute.
enum MacroStore: Equatable {
    /// Core Data: `@NSManaged` storage over a model.
    case coreData
    /// GRDB: a `Record` struct over SQLite tables derived from the entities.
    case grdb
    /// Both, in `#if canImport(DatabaseKitGRDB)` blocks: the engine the target links.
    case automatic

    /// The store an `@Entity` attribute names, `.automatic` when it names none.
    init(entity attribute: AttributeSyntax?) {
        let name = attribute?.labeledArguments.argument(labeled: "store")?.as(MemberAccessExprSyntax.self)?.declName.baseName.text
        switch name {
            case "coreData": self = .coreData
            case "grdb": self = .grdb
            default: self = .automatic
        }
    }

    /// The store of the `@Entity` enclosing a declaration, `.automatic` without one.
    init(enclosing context: some MacroExpansionContext) {
        var entity: AttributeSyntax?
        for enclosing in context.lexicalContext {
            if let classDecl = enclosing.as(ClassDeclSyntax.self) {
                entity = classDecl.attributes.first(named: "Entity")
                break
            }
        }
        self.init(entity: entity)
    }

    /// The module of the engine, which the generated code qualifies its types with.
    var module: String {
        switch self {
            case .coreData: "DatabaseKitCoreData"
            case .grdb, .automatic: "DatabaseKitGRDB"
        }
    }

    /// The base class the entities of the store inherit from, for the diagnostics.
    var baseClass: String {
        switch self {
            case .coreData: "NSManagedObject"
            case .grdb: "DatabaseEntity"
            case .automatic: "the engine's base class"
        }
    }
}
