import SwiftSyntax
import SwiftSyntaxMacros
import SwiftDiagnostics

/// `@Stored(\Note.Record.a_kind, default: .note, access: .readWrite) var kind: Kind` becomes a
/// computed property reading and writing the `a_kind` column of the class's record through
/// `StoredAccessor`, whose overloads pick the conversion from the two types.
///
/// The key path names the column as the record holds it (`\Note.Record.a_kind`), only its last
/// component read; the class declares the column with `@Attribute` elsewhere, or in a
/// hand-written record.
public struct StoredMacro: AccessorMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        let annotation: StoredAnnotation
        do {
            annotation = try StoredAnnotation(declaration, attribute: node)
        }
        catch {
            context.diagnose(Diagnostic(node: node, message: error.diagnostic))
            return []
        }
        var recordProperty = "record"
        for enclosing in context.lexicalContext {
            if let classDecl = enclosing.as(ClassDeclSyntax.self) {
                let isSubEntity = classDecl.attributes.first(named: "Entity")?.labeledArguments.argument(labeled: "parent").map { $0.as(NilLiteralExprSyntax.self) == nil } ?? false
                recordProperty = StorageExpansion.recordProperty(className: classDecl.name.text, isSubEntity: isSubEntity)
                break
            }
        }
        let storage = "self.\(recordProperty).\(annotation.storageName)"
        let read: String
        if let defaultValue = annotation.defaultValue {
            read = "DatabaseKitGRDB.StoredAccessor.read(\(storage), default: \(defaultValue))"
        }
        else {
            read = "DatabaseKitGRDB.StoredAccessor.read(\(storage))"
        }
        var accessors: [AccessorDeclSyntax] = [
            """
            get {
                \(raw: read)
            }
            """
        ]
        if annotation.isReadWrite {
            accessors.append(
                """
                set {
                    \(raw: storage) = DatabaseKitGRDB.StoredAccessor.write(newValue)
                }
                """
            )
        }
        return accessors
    }
}
