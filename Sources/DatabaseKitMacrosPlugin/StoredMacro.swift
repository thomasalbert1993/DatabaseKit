import SwiftSyntax
import SwiftSyntaxMacros
import SwiftDiagnostics

/// `@Stored(\.a_kind, default: .note, access: .readWrite) var kind: Kind` becomes a computed
/// property reading and writing the `a_kind` storage through `StoredAccessor`, whose overloads
/// pick the conversion from the two types.
///
/// The storage is the class's `a_kind`: the `@NSManaged` property of a Core Data entity, or the
/// property `@Entity` forwards to the record of a GRDB one. On an entity declared
/// `store: .grdb`, the key path may name a column of a hand-written record
/// (`\Note.Record.a_kind`): the accessor then reads `record.a_kind`.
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
        var storage = "self.\(annotation.storageName)"
        if MacroStore(enclosing: context) == .grdb {
            var recordProperty = "record"
            for enclosing in context.lexicalContext {
                if let classDecl = enclosing.as(ClassDeclSyntax.self) {
                    let isSubEntity = classDecl.attributes.first(named: "Entity")?.labeledArguments.argument(labeled: "parent").map { $0.as(NilLiteralExprSyntax.self) == nil } ?? false
                    recordProperty = StorageExpansion.recordProperty(className: classDecl.name.text, isSubEntity: isSubEntity)
                    break
                }
            }
            storage = "self.\(recordProperty).\(annotation.storageName)"
        }
        let read: String
        if let defaultValue = annotation.defaultValue {
            read = "DatabaseKit.StoredAccessor.read(\(storage), default: \(defaultValue))"
        }
        else {
            read = "DatabaseKit.StoredAccessor.read(\(storage))"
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
                    \(raw: storage) = DatabaseKit.StoredAccessor.write(newValue)
                }
                """
            )
        }
        return accessors
    }
}
