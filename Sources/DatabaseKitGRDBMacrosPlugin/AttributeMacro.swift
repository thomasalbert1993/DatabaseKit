import SwiftSyntax
import SwiftSyntaxMacros
import SwiftDiagnostics

/// `@Attribute("a_sortOrder", storeAs: Int32.self) var order: Int` turns the property into the
/// accessor of its column, which the enclosing `@Entity` declares in the class's record.
public struct AttributeMacro: AccessorMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        StorageExpansion.accessors(of: node, declaration, role: .attribute, macro: "Attribute", in: context)
    }
}

/// `@Relationship var notes: [Note]` reads the targets the graph finds for the relationship the
/// enclosing `@Entity` declares, zombie-safe.
public struct RelationshipMacro: AccessorMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        StorageExpansion.accessors(of: node, declaration, role: .relationship, macro: "Relationship", in: context)
    }
}

/// The accessors both macros share. The storage is declared by the enclosing `@Entity`: a peer
/// macro with arbitrary names makes every member lookup of the class expand it, so a `default:
/// Kind.note` naming a nested type would be a circular reference.
enum StorageExpansion {

    /// The call telling an `AccessObserving` entity its column `name` is read.
    static func willAccess(_ name: String) -> String {
        "DatabaseKitGRDB.StoredAccessor.willAccess(self, \\Columns.Type.\(name))"
    }

    /// The name of the record property of a class: `record` on a root, `<name>Record` on a
    /// sub-entity (the root's is inherited, a stored property can't be redeclared).
    static func recordProperty(className: String, isSubEntity: Bool) -> String {
        isSubEntity ? className.lowercasedFirst + "Record" : "record"
    }

    /// The name of the static relationship a to-many property reads through: `tagsRelation`.
    static func relationProperty(_ domainName: String) -> String {
        domainName + "Relation"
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
        guard let entity = annotation.enclosingEntity(in: context), let classDecl = annotation.enclosingClass(in: context) else {
            context.diagnose(Diagnostic(node: node, message: MacroDiagnostic("missingEntity", "'@\(macro)' requires '@Entity' on the enclosing class, which declares the storage")))
            return []
        }
        // A sub-entity when `parent:` names the superclass (as `@Entity` decides it)
        let parent = entity.labeledArguments.argument(labeled: "parent")?.as(MemberAccessExprSyntax.self).flatMap { access in
            access.declName.baseName.text == "self" ? access.base?.trimmedDescription : nil
        }
        let superclass = classDecl.inheritanceClause?.inheritedTypes.first?.type.trimmedDescription
        let isSubEntity = parent != nil && parent == superclass
        let className = classDecl.name.text
        let storageName = annotation.storageName(in: context)
        let storage = "self.\(recordProperty(className: className, isSubEntity: isSubEntity)).\(storageName)"
        let read: String
        var write: String
        if let coder = annotation.coder {
            read = "\(coder).decode(\(storage))"
            write = "\(storage) = \(coder).encode(newValue)"
        }
        else if annotation.isToMany {
            // The targets the graph finds for the relationship, filtered by the target type's
            // conformances (overload resolution)
            let targets = "self.graph.toMany(\(className).\(relationProperty(annotation.domainName)), of: self)"
            if annotation.isSorted {
                read = "DatabaseKitGRDB.StoredAccessor.readSorted\(annotation.isUnfiltered ? "Unfiltered" : "")(\(targets))"
            }
            else if annotation.isUnfiltered {
                read = "DatabaseKitGRDB.StoredAccessor.readUnfiltered(\(targets))"
            }
            else {
                read = "DatabaseKitGRDB.StoredAccessor.read(\(targets))"
            }
            write = "try? self.graph.setToMany(\(className).\(relationProperty(annotation.domainName)), of: self, targets: newValue)"
        }
        else if role == .relationship {
            let target = annotation.relationshipTarget ?? ""
            let object = "self.graph.toOne(\(target).self, id: \(storage))"
            read = annotation.isUnfiltered ? "DatabaseKitGRDB.StoredAccessor.readUnfiltered(\(object))" : "DatabaseKitGRDB.StoredAccessor.read(\(object))"
            write = "\(storage) = DatabaseKitGRDB.StoredAccessor.write(newValue)"
        }
        else {
            read = annotation.defaultValue.map { "DatabaseKitGRDB.StoredAccessor.read(\(storage), default: \($0))" }
                ?? "DatabaseKitGRDB.StoredAccessor.read(\(storage))"
            write = "\(storage) = DatabaseKitGRDB.StoredAccessor.write(newValue)"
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
            statements.append("return DatabaseKitGRDB.StoredAccessor.read(targets, through: \(keyPath))")
            write = ""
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
        if annotation.isReadWrite, !write.isEmpty {
            accessors.append(
                """
                set {
                    \(raw: write)
                }
                """
            )
        }
        return accessors
    }
}

extension String {
    /// The string with its first letter lowercased: `"Lens"` → `"lens"`.
    var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}
