import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct DatabaseKitMacrosPlugin: CompilerPlugin {
    let providingMacros: [any Macro.Type] = [
        EntityMacro.self,
        StoredMacro.self,
        StorageOnlyMacro.self,
        AttributeMacro.self,
        RelationshipMacro.self
    ]
}
