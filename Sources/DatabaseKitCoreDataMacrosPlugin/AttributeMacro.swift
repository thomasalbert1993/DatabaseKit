import SwiftSyntax
import SwiftSyntaxMacros
import SwiftDiagnostics

/// `@Attribute("a_sortOrder", storeAs: Int32.self) var order: Int` turns the property into the
/// accessor of its storage, which the enclosing `@Entity` declares.
public struct AttributeMacro: AccessorMacro {

    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        StorageExpansion.accessors(of: node, declaration, role: .attribute, macro: "Attribute", in: context)
    }
}

/// `@Relationship var notes: [Note]` reads the `r_notes: Set<Note>` storage the enclosing
/// `@Entity` declares, zombie-safe.
public struct RelationshipMacro: AccessorMacro {

    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        StorageExpansion.accessors(of: node, declaration, role: .relationship, macro: "Relationship", in: context)
    }
}

/// The accessors both macros share. The `@NSManaged` storage is declared by the enclosing
/// `@Entity`: a peer macro with arbitrary names makes every member lookup of the class expand it,
/// so a `default: Kind.note` naming a nested type would be a circular reference.
enum StorageExpansion {

    /// The call telling an `AccessObserving` entity its column `name` is read.
    static func willAccess(_ name: String) -> String {
        "DatabaseKitCoreData.StoredAccessor.willAccess(self, \\Columns.Type.\(name))"
    }

    static func accessors(
        of node: AttributeSyntax,
        _ declaration: some DeclSyntaxProtocol,
        role: AttributeAnnotation.Role,
        macro: String,
        in context: some MacroExpansionContext
    ) -> [AccessorDeclSyntax] {
        let annotation: AttributeAnnotation
        do {
            annotation = try AttributeAnnotation(declaration, attribute: node, role: role)
        }
        catch {
            context.diagnose(Diagnostic(node: node, message: error.diagnostic(macro)))
            return []
        }
        guard annotation.enclosingEntity(in: context) != nil else {
            context.diagnose(Diagnostic(node: node, message: MacroDiagnostic("missingEntity", "'@\(macro)' requires '@Entity' on the enclosing class, which declares the storage")))
            return []
        }
        guard let storageName = annotation.storageName(in: context) else {
            context.diagnose(Diagnostic(node: node, message: AttributeAnnotation.Failure.missingStorageName.diagnostic(macro)))
            return []
        }

        let storage = "self.\(storageName)"
        let read: String
        let write: String
        if let coder = annotation.coder {
            read = "\(coder).decode(\(storage))"
            write = "\(coder).encode(newValue)"
        }
        else {
            // The filter a relationship reads through is picked by overload resolution, from
            // the target type: the macro can't see its conformances.
            if annotation.isSorted {
                read = "DatabaseKitCoreData.StoredAccessor.readSorted\(annotation.isUnfiltered ? "Unfiltered" : "")(\(storage))"
            }
            else if annotation.isUnfiltered {
                read = "DatabaseKitCoreData.StoredAccessor.readUnfiltered(\(storage))"
            }
            else {
                read = annotation.defaultValue.map { "DatabaseKitCoreData.StoredAccessor.read(\(storage), default: \($0))" }
                    ?? "DatabaseKitCoreData.StoredAccessor.read(\(storage))"
            }
            write = "DatabaseKitCoreData.StoredAccessor.write(newValue)"
        }
        // An `AccessObserving` entity is told of the read, picked by overload resolution too;
        // a hand-written `Columns` may lack the column.
        var statements: [String] = []
        if !annotation.enclosingClassDeclaresColumns(in: context) {
            statements.append(StorageExpansion.willAccess(annotation.domainName))
        }
        if let keyPath = annotation.throughKeyPath, let targetsType = annotation.throughTargetsType {
            // The targets typed, the filter is picked from the root's conformances; their
            // property is then read and cast to the exposed type.
            statements.append("let targets: \(targetsType) = \(read)")
            statements.append("return DatabaseKitCoreData.StoredAccessor.read(targets, through: \(keyPath))")
        }
        else {
            statements.append(statements.isEmpty ? read : "return \(read)")
        }
        let getter = statements.joined(separator: "\n")
        var accessors: [AccessorDeclSyntax] = [
            """
            get {
                \(raw: getter)
            }
            """
        ]
        if annotation.isReadWrite {
            accessors.append(
                """
                set {
                    \(raw: storage) = \(raw: write)
                }
                """
            )
        }
        return accessors
    }
}
