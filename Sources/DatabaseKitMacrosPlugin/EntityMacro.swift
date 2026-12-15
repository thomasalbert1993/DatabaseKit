import SwiftSyntax
import SwiftSyntaxMacros
import SwiftDiagnostics

/// `@Entity(store:attributePrefix:relationshipPrefix:…)` generates the storage of an entity, the
/// nested `Query`, `Sort`, assignments, `Columns`, `StoredValues` and `Faker` types, its static
/// `Field`s and the members its engine calls, from its `@Attribute` and `@Relationship`
/// declarations.
///
/// The storage depends on the engine: `@NSManaged` properties for Core Data, a `Record` struct
/// read from a row and the members the graph and the schema read for GRDB. The typed members
/// are the same on both; what differs in them is generated once per engine in
/// `#if canImport(DatabaseKitGRDB)` blocks when the store is `.automatic`.
///
/// No operator is generated: operators declared in macro-generated types are not found by the
/// compiler from files it type-checks before expanding the macro. The boolean operators of
/// `Query` and the comparison operators of `Field` live in the package.
public struct EntityMacro: MemberMacro {

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let store = MacroStore(entity: node)
        guard let classDecl = declaration.as(ClassDeclSyntax.self) else {
            let base = store == .automatic ? "a class of an engine's base class" : "a\(store == .coreData ? "n" : "") \(store.baseClass) subclass"
            context.diagnose(Diagnostic(node: node, message: MacroDiagnostic("notAClass", "'@Entity' can only be applied to \(base)")))
            return []
        }
        switch store {
        case .coreData, .grdb:
            return EntityModel(classDecl, attribute: node, store: store, context: context, diagnoses: true).render()
        case .automatic:
            // Both engines' expansions, the common members once: the GRDB model reports the
            // diagnostics, the Core Data one stays silent.
            let grdb = EntityModel(classDecl, attribute: node, store: .grdb, context: context, diagnoses: true)
            let coreData = EntityModel(classDecl, attribute: node, store: .coreData, context: context, diagnoses: false)
            return EntityModel.renderAutomatic(grdb: grdb, coreData: coreData)
        }
    }
}


//-------------------
// MARK: Model
//-------------------

/// What the macro knows about an entity once its members are read, for one engine.
struct EntityModel {

    /// One column or relationship and how it is exposed.
    struct Property {
        enum Kind {
            /// A scalar attribute, queried with `Match<Exposed>`.
            case attribute(exposedType: String)
            /// A to-one relationship, queried by nullability or by the target's query.
            case toOne(target: String)
            /// A to-many relationship, queried with `CollectionMatch<Element>`.
            case toMany(element: String)
        }
        let storageName: String
        let domainName: String
        let kind: Kind
        let docCommentLines: [String]
        /// Whether `@Entity` writes `var domainName: Type { storage }` itself (Core Data's storage
        /// written by hand, without `@Attribute`).
        let generatesAccessor: Bool
        /// Whether `@Entity` writes `static var domainName: Field<Entity, Type>` itself.
        let generatesField: Bool
        /// The type of the storage: the column's, the related object's (Core Data), `nil` for a
        /// GRDB to-many, which has no column.
        let storageType: String?
        /// The coder of a coded column, which its queries and assignments encode with.
        let coder: String?
        /// The fallback the accessor reads for an undecodable value, written as the column's
        /// default (GRDB).
        let defaultValue: String?
        /// Whether the exposed value can be compared: a type holding `Any` can't, and gets no
        /// equality member, sort or field.
        let isComparable: Bool
        /// Whether the column is the entity's soft-deletion mark (`softDeletion`): it gets no query
        /// member nor field, which would shadow `SoftDeletable`'s `.deleted(_:)`.
        let isSoftDeletionMark: Bool
        /// How a to-many relationship finds its targets, and its order (GRDB).
        let toManyKind: AttributeAnnotation.ToManyKind?
        let orderedBy: String?
        /// Whether the targets are deleted with the owner (`deleteRule: .cascade`, GRDB).
        var cascades: Bool = false
        /// The access the storage mirrors.
        let access: String
        /// Whether the property comes from an `@Attribute` / `@Relationship` declaration, or from
        /// storage written by hand (Core Data), which the class exposes itself.
        let isAnnotated: Bool

        /// The type of the relationship or attribute as `Match` takes it: the exposed value,
        /// `Target?` for a to-one.
        var matchType: String {
            switch kind {
            case .attribute(let exposedType): return exposedType
            case .toOne(let target): return "\(target)?"
            case .toMany(let element): return "[\(element)]"
            }
        }
    }

    /// How the generated types are shaped, from where the entity sits in its hierarchy.
    enum Shape: Equatable {
        /// A final entity at the root: structs.
        case finalRoot
        /// A non-final entity at the root of a hierarchy: classes its sub-entities' types inherit from.
        case openRoot
        /// An entity inheriting from another entity: classes inheriting from the parent's.
        case subEntity(parent: String)
    }

    let store: MacroStore
    let typeName: String
    let access: String
    let shape: Shape
    let isFinal: Bool
    /// Whether the generated storage is `private` (`storageAccess: .private`): only the class body
    /// reads it, everything else goes through the accessors and `stored`.
    let isStoragePrivate: Bool
    /// The table (`table:`), the class name by default; a sub-entity's is its parent's (GRDB).
    let tableName: String?
    /// The column telling the sub-entities apart (`typeColumn:`), on a root (GRDB).
    let typeColumn: String?
    /// The value of the type column for this entity (`typeValue:`), the class name by default (GRDB).
    let typeValue: String?
    /// Whether the entity is abstract (`abstract: true`) (GRDB).
    let isAbstract: Bool
    /// Whether the class declares a `stored` member itself, which the macro doesn't generate again.
    private(set) var declaresStored = false
    /// Whether the class declares `idKey` itself.
    private(set) var declaresIDKey = false
    private(set) var properties: [Property] = []
    /// The nested types the class declares itself, which the macro doesn't generate again.
    private(set) var handWrittenTypes: Set<String> = []
    /// The `@NSManaged` storage of the `@Attribute` / `@Relationship` declarations (Core Data).
    private(set) var managedDeclarations: [(name: String, type: String, access: String)] = []

    /// Members of the base classes and protocols a generated accessor would clash with.
    static let reservedInstanceNames: Set<String> = [
        "description", "debugDescription", "hash", "hashValue", "superclass", "classForCoder",
        "entity", "objectID", "managedObjectContext", "isInserted", "isUpdated", "isDeleted", "isFault",
        "hasChanges", "hasPersistentChangedValues", "faultingState", "changedValues", "committedValues",
        "observationInfo", "isProxy", "isZombie", "nilIfZombie", "didUpdate", "entityName", "idKey",
        "stored", "deleted", "inserted", "updated", "fault", "didCreate", "isSoftDeleted", "nilIfSoftDeleted",
        "graph", "isDirty", "record", "reference", "databaseContext", "markDirty", "encodeStorage",
        "hasStorageChanges", "didSaveStorage", "reloadStorage", "storageValue", "setStorageValue", "cascadeDeletion"
    ]

    /// Class members a generated field would clash with.
    static let reservedStaticNames: Set<String> = [
        "description", "debugDescription", "hash", "superclass", "entity", "fetchRequest", "entityName", "idKey",
        "tableName", "typeColumn", "typeValue", "parentEntityType", "isAbstract", "ownColumnDefinitions",
        "joinTableDefinitions", "toManyRelations", "Query", "Sort", "AttributeAssignment", "Assignment",
        "Columns", "StoredValues", "Faker", "FakeAssignment", "Schema", "ID", "Record", "RootEntity"
    ]

    init(_ classDecl: ClassDeclSyntax, attribute: AttributeSyntax, store: MacroStore, context: some MacroExpansionContext, diagnoses: Bool) {
        self.store = store
        typeName = classDecl.name.text
        access = classDecl.modifiers.generatedAccessPrefix
        let arguments = attribute.labeledArguments
        let attributePrefix = arguments.argument(labeled: "attributePrefix")?.stringLiteralValue ?? ""
        let relationshipPrefix = arguments.argument(labeled: "relationshipPrefix")?.stringLiteralValue ?? ""
        let generatesAccessors = arguments.argument(labeled: "generatesAccessors")?.as(BooleanLiteralExprSyntax.self)?.literal.tokenKind != .keyword(.false)
        isStoragePrivate = arguments.argument(labeled: "storageAccess")?.as(MemberAccessExprSyntax.self)?.declName.baseName.text == "private"
        tableName = arguments.argument(labeled: "table")?.stringLiteralValue
        typeColumn = arguments.argument(labeled: "typeColumn")?.stringLiteralValue
        typeValue = arguments.argument(labeled: "typeValue")?.stringLiteralValue
        isAbstract = arguments.argument(labeled: "abstract")?.as(BooleanLiteralExprSyntax.self)?.literal.tokenKind == .keyword(.true)

        // A sub-entity names its parent (`parent: Asset.self`), which must be its superclass, first
        // in the inheritance clause. Without it, the entity is a root: its superclass is the
        // engine's base class or a plain base class.
        isFinal = classDecl.modifiers.contains { $0.name.tokenKind == .keyword(.final) }
        let parentArgument = arguments.argument(labeled: "parent")
        let parent = parentArgument?.as(MemberAccessExprSyntax.self).flatMap { access in
            access.declName.baseName.text == "self" ? access.base?.trimmedDescription : nil
        }
        let superclass = classDecl.inheritanceClause?.inheritedTypes.first?.type.trimmedDescription
        if let parentArgument, parentArgument.as(NilLiteralExprSyntax.self) == nil {
            if let parent, parent == superclass {
                shape = .subEntity(parent: parent)
            }
            else {
                if diagnoses {
                    context.diagnose(Diagnostic(node: parentArgument, message: MacroDiagnostic(
                        "parentNotSuperclass",
                        "'parent:' must name the superclass, first in the inheritance clause: '\(superclass ?? store.baseClass).self'"
                    )))
                }
                shape = isFinal ? .finalRoot : .openRoot
            }
        }
        else {
            shape = isFinal ? .finalRoot : .openRoot
        }

        var storages: [(name: String, type: TypeSyntax, node: TypeSyntax, docCommentLines: [String], role: AttributeAnnotation.Role?)] = []
        var coders: [String: String] = [:]
        var declared: [AttributeAnnotation] = []
        var excluded: Set<String> = []
        var annotations: [String: StoredAnnotation] = [:]
        var instanceNames: Set<String> = []
        var staticNames: Set<String> = []

        for member in classDecl.memberBlock.members {
            let decl = member.decl
            if let variable = decl.as(VariableDeclSyntax.self) {
                let isStatic = variable.modifiers.contains { $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class) }
                for binding in variable.bindings {
                    if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text {
                        if isStatic {
                            staticNames.insert(name)
                        }
                        else {
                            instanceNames.insert(name)
                        }
                    }
                }
                if store == .coreData, variable.attributes.first(named: "NSManaged") != nil {
                    // Core Data storage written by hand, exposed by `@Stored` or an accessor
                    let isStorageOnly = variable.attributes.first(named: "StorageOnly") != nil
                    for binding in variable.bindings {
                        guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                              let type = binding.typeAnnotation?.type else { continue }
                        storages.append((name, type.trimmed, type, variable.docCommentLines, nil))
                        if isStorageOnly {
                            excluded.insert(name)
                        }
                    }
                }
                else if let attribute = variable.attributes.first(named: "Attribute"),
                        let annotation = try? AttributeAnnotation(variable, attribute: attribute, role: .attribute) {
                    declared.append(annotation)
                }
                else if let attribute = variable.attributes.first(named: "Relationship"),
                        let annotation = try? AttributeAnnotation(variable, attribute: attribute, role: .relationship) {
                    declared.append(annotation)
                }
                else if store == .coreData, let stored = variable.attributes.first(named: "Stored"),
                        let annotation = try? StoredAnnotation(variable, attribute: stored) {
                    // The first declaration exposing a storage property names it in the queries.
                    if annotations[annotation.storageName] == nil {
                        annotations[annotation.storageName] = annotation
                    }
                }
            }
            else if let function = decl.as(FunctionDeclSyntax.self) {
                let isStatic = function.modifiers.contains { $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class) }
                if isStatic {
                    staticNames.insert(function.name.text)
                }
                else {
                    instanceNames.insert(function.name.text)
                }
            }
            else if let nested = decl.asProtocol(NamedDeclSyntax.self) {
                instanceNames.insert(nested.name.text)
                staticNames.insert(nested.name.text)
                handWrittenTypes.insert(nested.name.text)
            }
        }
        declaresStored = instanceNames.contains("stored")
        declaresIDKey = staticNames.contains("idKey")

        // The soft-deletion mark the class declares (`static var softDeletion: SoftDeletion { .flag("a_deleted") }`).
        let softDeletionKey: String? = classDecl.memberBlock.members.lazy.compactMap { member -> String? in
            guard let variable = member.decl.as(VariableDeclSyntax.self),
                  variable.bindings.contains(where: { $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == "softDeletion" }) else {
                return nil
            }
            return variable.softDeletionKey
        }.first

        // The declarations: a column each, typed for the engine.
        for annotation in declared {
            let storageName = annotation.storageName(attributePrefix: attributePrefix, relationshipPrefix: relationshipPrefix)
            // A storage sharing the property's name is refused by the accessor macro
            guard storageName != annotation.domainName else { continue }
            let kind: Property.Kind
            let storageType: String?
            switch annotation.role {
            case .attribute:
                kind = .attribute(exposedType: annotation.exposedType.trimmedDescription)
                storageType = annotation.storageType
            case .relationship:
                let target = annotation.relationshipTarget ?? ""
                if annotation.isToMany {
                    kind = .toMany(element: target)
                    storageType = store == .coreData ? "Set<\(target)>" : nil
                } else {
                    kind = .toOne(target: target)
                    storageType = store == .coreData ? "\(target)?" : "\(target).ID?"
                }
            }
            if store == .coreData, let storageType {
                managedDeclarations.append((storageName, storageType, annotation.accessPrefix))
            }
            if let coder = annotation.coder {
                coders[storageName] = coder.trimmedDescription
            }
            // A column holding `Any`, exposed or stored, an attribute stored as a collection (a
            // transformable, JSON: not compared as a value) and one declared `.opaque` have no
            // equality, no sort and no field. The stored type decides: a coded collection is
            // compared through its coder's encoding.
            let storageSyntax = storageType.map { TypeSyntax(stringLiteral: $0) }
            let isTransformable: Bool
            if case .attribute = kind, let storageSyntax {
                isTransformable = (storageSyntax.optionalWrappedType ?? storageSyntax).isCollection
            } else {
                isTransformable = false
            }
            let isComparable = !annotation.exposedType.holdsAny
                && !(storageSyntax?.holdsAny ?? false)
                && !isTransformable
                && !annotation.isOpaque
            // A coded column has no static field: `Field` carries a key, not a coder.
            let generatesField = annotation.coder == nil
                && storageName != softDeletionKey
                && isComparable
                && !staticNames.contains(annotation.domainName)
                && !Self.reservedStaticNames.contains(annotation.domainName)
            properties.append(Property(
                storageName: storageName,
                domainName: annotation.domainName,
                kind: kind,
                docCommentLines: annotation.docCommentLines,
                generatesAccessor: false,
                generatesField: generatesField,
                storageType: storageType,
                coder: annotation.coder?.trimmedDescription,
                defaultValue: annotation.defaultValue?.trimmedDescription,
                isComparable: isComparable,
                isSoftDeletionMark: storageName == softDeletionKey,
                toManyKind: annotation.toManyKind,
                orderedBy: annotation.orderedBy?.trimmedDescription,
                cascades: annotation.isCascade,
                access: annotation.accessPrefix,
                isAnnotated: true
            ))
        }

        // Core Data storage written by hand: one prefix for both kinds (`cd_`) means the type tells
        // them apart, a value type being an attribute and anything else — an entity, a set of
        // entities — a relationship.
        let hasSharedPrefix = !attributePrefix.isEmpty && attributePrefix == relationshipPrefix
        for storage in storages where !excluded.contains(storage.name) {
            let isPrefixedByShared = hasSharedPrefix && storage.name.hasPrefix(attributePrefix)
            let isRelationship = isPrefixedByShared ? !storage.type.isAttributeValueType : (!relationshipPrefix.isEmpty && storage.name.hasPrefix(relationshipPrefix))
            let isAttribute = isPrefixedByShared ? storage.type.isAttributeValueType : (!attributePrefix.isEmpty && storage.name.hasPrefix(attributePrefix))
            let isUnprefixed = attributePrefix.isEmpty && relationshipPrefix.isEmpty
            let prefix: String
            if isRelationship {
                prefix = relationshipPrefix
            }
            else if isAttribute {
                prefix = attributePrefix
            }
            else if isUnprefixed {
                prefix = ""
            }
            else {
                // Not one of ours: a storage property outside both prefixes.
                continue
            }
            let annotation = annotations[storage.name]
            let domainName = annotation?.domainName ?? String(storage.name.dropFirst(prefix.count))
            let docCommentLines = annotation?.docCommentLines ?? storage.docCommentLines
            let kind: Property.Kind
            // A prefixed attribute is an attribute whatever its type (a transformable `Set<String>`);
            // without prefixes, a set of standard values is one too.
            let canBeRelationship = isRelationship || (isUnprefixed && !(storage.type.setElementType?.isStandardValueType ?? false))
            if canBeRelationship, let element = storage.type.setElementType {
                kind = .toMany(element: element.trimmedDescription)
            }
            else if canBeRelationship, storage.type.isUntypedCollection {
                if diagnoses {
                    context.diagnose(Diagnostic(
                        node: Syntax(storage.node),
                        message: MacroDiagnostic("untypedCollection", "'@Entity' skips '\(storage.name)': declare it as 'Set<Target>' to query it", severity: .warning)
                    ))
                }
                continue
            }
            else if isRelationship {
                kind = .toOne(target: (storage.type.optionalWrappedType ?? storage.type).trimmedDescription)
            }
            else {
                kind = .attribute(exposedType: annotation?.exposedType.trimmedDescription ?? storage.type.trimmedDescription)
            }
            let generatesAccessor = generatesAccessors
                && annotation == nil
                && domainName != storage.name
                && !instanceNames.contains(domainName)
                && !Self.reservedInstanceNames.contains(domainName)
            let isTransformable: Bool
            if case .attribute = kind {
                isTransformable = (storage.type.optionalWrappedType ?? storage.type).isCollection
            } else {
                isTransformable = false
            }
            let isComparable = !storage.type.holdsAny
                && !(annotation?.exposedType.holdsAny ?? false)
                && !isTransformable
                && !(annotation?.isOpaque ?? false)
            let generatesField = coders[storage.name] == nil
                && storage.name != softDeletionKey
                && isComparable
                && !staticNames.contains(domainName)
                && !Self.reservedStaticNames.contains(domainName)
            properties.append(Property(
                storageName: storage.name,
                domainName: domainName,
                kind: kind,
                docCommentLines: docCommentLines,
                generatesAccessor: generatesAccessor,
                generatesField: generatesField,
                storageType: storage.type.trimmedDescription,
                coder: coders[storage.name],
                defaultValue: nil,
                isComparable: isComparable,
                isSoftDeletionMark: storage.name == softDeletionKey,
                toManyKind: nil,
                orderedBy: nil,
                access: "",
                isAnnotated: false
            ))
        }

        if store != .coreData {
            if case .subEntity = shape {
                // The identifier is the root's
            }
            else if !declaresIDKey, !properties.contains(where: { $0.domainName == "id" }), diagnoses {
                context.diagnose(Diagnostic(node: attribute, message: MacroDiagnostic("missingIdentifier", "'@Entity' needs an 'id' attribute, the row's primary key: '@Attribute var id: String'")))
            }
        }
    }


    //-------------------
    // MARK: Rendering
    //-------------------

    /// The expansion for one engine: its storage, the typed members, then the accessors of the
    /// storage written by hand (Core Data).
    func render() -> [DeclSyntax] {
        renderEngineSpecific() + renderCommon().flatMap(\.declarations) + renderTrailing()
    }

    /// The expansion for both engines, the common members once when they read the same: the
    /// storage and what differs in `#if canImport(DatabaseKitGRDB)` blocks.
    static func renderAutomatic(grdb: EntityModel, coreData: EntityModel) -> [DeclSyntax] {
        var declarations: [DeclSyntax] = []
        declarations.append(ifConfig(grdb: grdb.renderEngineSpecific(), coreData: coreData.renderEngineSpecific()))
        let grdbCommon = grdb.renderCommon()
        let coreDataCommon = coreData.renderCommon()
        for (grdbMember, coreDataMember) in zip(grdbCommon, coreDataCommon) {
            if grdbMember.declarations.map(\.description) == coreDataMember.declarations.map(\.description) {
                declarations.append(contentsOf: grdbMember.declarations)
            } else {
                declarations.append(ifConfig(grdb: grdbMember.declarations, coreData: coreDataMember.declarations))
            }
        }
        let trailing = coreData.renderTrailing()
        if !trailing.isEmpty {
            declarations.append(ifConfig(grdb: [], coreData: trailing))
        }
        return declarations
    }

    /// The accessors of the storage written by hand (Core Data), after the typed members.
    func renderTrailing() -> [DeclSyntax] {
        guard store == .coreData else { return [] }
        return properties.filter(\.generatesAccessor).map(renderAccessor)
    }

    /// One `#if canImport(DatabaseKitGRDB)` block: the GRDB declarations, else the Core Data ones.
    private static func ifConfig(grdb: [DeclSyntax], coreData: [DeclSyntax]) -> DeclSyntax {
        DeclSyntax(stringLiteral: """
        #if canImport(DatabaseKitGRDB)
        \(grdb.map(\.description).joined(separator: "\n"))
        #else
        \(coreData.map(\.description).joined(separator: "\n"))
        #endif
        """)
    }

    /// A member common to both engines, by name, to compare the two renderings.
    struct CommonMember {
        let name: String
        let declarations: [DeclSyntax]
    }

    /// The members both engines generate alike: the typed queries, sorts, assignments, columns,
    /// stored values, faker, the sub-entity entry points and the fields.
    func renderCommon() -> [CommonMember] {
        var members: [CommonMember] = []
        if !handWrittenTypes.contains("Query") {
            members.append(CommonMember(name: "Query", declarations: [renderQuery()]))
        }
        if !handWrittenTypes.contains("Sort") {
            members.append(CommonMember(name: "Sort", declarations: [renderSort()]))
        }
        if !handWrittenTypes.contains("AttributeAssignment") {
            members.append(CommonMember(name: "AttributeAssignment", declarations: [renderAttributeAssignment()]))
        }
        if !handWrittenTypes.contains("Assignment") {
            members.append(CommonMember(name: "Assignment", declarations: [renderAssignment()]))
        }
        if !handWrittenTypes.contains("Columns") {
            members.append(CommonMember(name: "Columns", declarations: [renderColumns()]))
        }
        if !handWrittenTypes.contains("StoredValues") && !declaresStored {
            members.append(CommonMember(name: "StoredValues", declarations: renderStoredValues()))
        }
        if !handWrittenTypes.contains("Faker") {
            members.append(CommonMember(name: "Faker", declarations: [renderFaker()]))
        }
        // A final entity's own assignments, for `FakeProviding`: a sub-entity's `Assignment` is
        // its parent's to the protocols, the root's.
        if isFinal && !handWrittenTypes.contains("FakeAssignment") {
            members.append(CommonMember(name: "FakeAssignment", declarations: [DeclSyntax(stringLiteral: """
            /// The assignments of `\(typeName)`, its parent's included, for `FakeProviding`, generated by `@Entity`.
            \(access)typealias FakeAssignment = Assignment
            """)]))
        }
        if case .subEntity = shape {
            members.append(CommonMember(name: "entryPoints", declarations: renderSubEntityEntryPoints()))
        }
        for property in properties where property.generatesField {
            members.append(CommonMember(name: "field.\(property.domainName)", declarations: [renderField(property)]))
        }
        return members
    }

    /// The storage the engine reads: `@NSManaged` properties and the hand-written storage's
    /// accessors for Core Data; the record, its forwarding properties, the storage hooks, the
    /// entity statics and the relationships for GRDB.
    func renderEngineSpecific() -> [DeclSyntax] {
        switch store {
        case .coreData:
            var declarations: [DeclSyntax] = managedDeclarations.map { storage in
                DeclSyntax(stringLiteral: "@NSManaged \(isStoragePrivate ? "private " : storage.access)var \(storage.name): \(storage.type)")
            }
            // The identifier column, from the `id` attribute, unless the class names it (or inherits it)
            if !isSubEntity, !declaresIDKey, let id = properties.first(where: { $0.domainName == "id" && $0.isAnnotated }), case .attribute = id.kind {
                declarations.append(DeclSyntax(stringLiteral: """
                /// The attribute storing the identifier, generated by `@Entity`.
                \(access)static var idKey: String {
                    "\(id.storageName)"
                }
                """))
            }
            return declarations
        case .grdb, .automatic:
            var declarations: [DeclSyntax] = []
            if !handWrittenTypes.contains("Record") {
                declarations.append(renderRecord())
            }
            declarations.append(contentsOf: renderStorage())
            declarations.append(contentsOf: renderForwarding())
            declarations.append(contentsOf: renderEntityStatics())
            declarations.append(contentsOf: renderRelations())
            declarations.append(contentsOf: renderCascadeDeletion())
            return declarations
        }
    }

    /// The deletion of the targets of the `deleteRule: .cascade` relationships with their owner
    /// (GRDB): `cascadeDeletion()`, the parent's first.
    private func renderCascadeDeletion() -> [DeclSyntax] {
        let cascading = properties.filter(\.cascades)
        guard !cascading.isEmpty else {
            return []
        }
        let statements = cascading.map { property -> String in
            switch property.kind {
            case .toMany:
                return "for target in self.\(property.storageName) { graph.delete(target) }"
            case .toOne:
                return "if let target = self.\(property.storageName) { graph.delete(target) }"
            case .attribute:
                return ""
            }
        }.filter { !$0.isEmpty }
        let memberAccess = isFinal ? access : classAccess
        return [DeclSyntax(stringLiteral: """
        /// Deletes the targets of the relationships declared `deleteRule: .cascade` with the object, generated by `@Entity`.
        \(memberAccess)override func cascadeDeletion() {
            super.cascadeDeletion()
            \(statements.joined(separator: "\n    "))
        }
        """)]
    }

    private func doc(_ lines: [String], indent: String) -> String {
        lines.map { "\(indent)\($0)\n" }.joined()
    }

    /// The access of a generated class: `open` for a public entity, so that the sub-entities of
    /// another module inherit it.
    private var classAccess: String {
        access == "public " ? "open " : access
    }

    /// The type the generated static members return: the type's own name in a struct, `Self` in
    /// a class, so that a sub-entity's query built from a parent's member is the sub-entity's.
    private func memberType(_ name: String) -> String {
        shape == .finalRoot ? name : "Self"
    }

    /// The record property of a GRDB class: `record` on a root, `<name>Record` on a sub-entity.
    private var recordProperty: String {
        if case .subEntity = shape {
            return StorageExpansion.recordProperty(className: typeName, isSubEntity: true)
        }
        return "record"
    }

    private var isSubEntity: Bool {
        if case .subEntity = shape { return true }
        return false
    }

    /// The engine's module, which the generated code qualifies the engine's types with.
    private var module: String {
        store.module
    }

    /// The opening of a generated type up to its members: a struct for a final entity, a class
    /// for an open root, a class inheriting the parent's for a sub-entity, which declares no
    /// storage of its own.
    ///
    /// - Parameter storage: The stored members and initializer, given the initializer's
    ///   modifier (`required ` in a class).
    private func typeOpening(_ name: String, conformance: String, storage: (_ initModifier: String) -> String) -> String {
        switch shape {
        case .finalRoot:
            return "\(access)struct \(name): \(conformance) {\n\(storage(""))"
        case .openRoot:
            return "\(classAccess)class \(name): \(conformance) {\n\(storage("required "))"
        case .subEntity(let parent):
            return "\(isFinal ? "\(access)final " : classAccess)class \(name): \(parent).\(name) {\n"
        }
    }


    //-------------------
    // MARK: GRDB storage
    //-------------------

    /// The columns of the class as a record: one property per attribute and to-one relationship,
    /// at its default, and the type column on the root of a hierarchy.
    private func renderRecord() -> DeclSyntax {
        var members = ""
        var definitions: [String] = []
        for property in properties {
            guard let storageType = property.storageType else { continue }
            let docLines = property.docCommentLines.isEmpty
                ? "    /// The stored form of `\(property.domainName)`.\n"
                : doc(property.docCommentLines, indent: "    ")
            let defaultValue: String
            if let value = property.defaultValue, property.coder == nil {
                defaultValue = "DatabaseKit.StoredAccessor.write(\(value)) as \(storageType)"
            } else {
                defaultValue = "\(module).columnDefault()"
            }
            members += "\(docLines)    \(access)var \(property.storageName): \(storageType) = \(defaultValue)\n"
            let references: String
            if case .toOne(let target) = property.kind {
                references = "\(target).tableName"
            } else {
                references = "nil"
            }
            definitions.append("\(module).ColumnDefinition(name: \"\(property.storageName)\", affinity: \(module).ColumnDefinition.affinity(of: \(storageType).self), isOptional: \(storageType).columnIsOptional, references: \(references))")
        }
        if let typeColumn, !isSubEntity {
            members += "    /// The entity of the row, in a hierarchy.\n    \(access)var \(typeColumn): String = \"\"\n"
        }
        return DeclSyntax(stringLiteral: """
        /// The columns of `\(typeName)`, generated by `@Entity`: read from a row, written to one.
        \(access)struct Record: \(module).EntityRecord {
        \(members)
            \(access)init() {
            }

            \(access)static var columnDefinitions: [\(module).ColumnDefinition] {
                [\(definitions.joined(separator: ", "))]
            }
        }
        """)
    }

    /// The record property, the initializers and the storage hooks the graph calls.
    private func renderStorage() -> [DeclSyntax] {
        let storageAccess = isStoragePrivate ? "private " : access
        let property = recordProperty
        let loaded = "loaded" + property.prefix(1).uppercased() + property.dropFirst()
        var declarations: [DeclSyntax] = [
            DeclSyntax(stringLiteral: """
            /// The columns of `\(typeName)` as stored, generated by `@Entity`: a change marks the object dirty.
            \(storageAccess)var \(property): Record {
                didSet {
                    markDirty()
                }
            }
            """),
            DeclSyntax(stringLiteral: """
            /// The columns as loaded, to write only when something changed.
            private var \(loaded): Record
            """),
        ]
        let superRow = isSubEntity ? "try super.init(row: row, graph: graph)" : "super.init(graph: graph, isInserted: false)"
        let superNew = isSubEntity ? "super.init(graph: graph)" : "super.init(graph: graph, isInserted: true)"
        declarations.append(DeclSyntax(stringLiteral: """
        /// Wraps a row read from the table, generated by `@Entity`.
        \(access)required init(row: GRDB.Row, graph: \(module).EntityGraph) throws {
            \(property) = try Record(row: row)
            \(loaded) = \(property)
            \(superRow)
        }
        """))
        declarations.append(DeclSyntax(stringLiteral: """
        /// A new object, every column at its default, generated by `@Entity`.
        \(access)required init(graph: \(module).EntityGraph) {
            \(property) = Record()
            \(loaded) = \(property)
            \(superNew)
        }
        """))
        declarations.append(DeclSyntax(stringLiteral: """
        \(access)override func encodeStorage(into values: inout [String: GRDB.DatabaseValue]) throws {
            try super.encodeStorage(into: &values)
            values.merge(try \(property).databaseDictionary) { _, own in own }
        }
        """))
        declarations.append(DeclSyntax(stringLiteral: """
        \(access)override var hasStorageChanges: Bool {
            super.hasStorageChanges || \(property) != \(loaded)
        }
        """))
        declarations.append(DeclSyntax(stringLiteral: """
        \(access)override func didSaveStorage() {
            super.didSaveStorage()
            \(loaded) = \(property)
        }
        """))
        declarations.append(DeclSyntax(stringLiteral: """
        \(access)override func reloadStorage(from row: GRDB.Row) throws {
            try super.reloadStorage(from: row)
            \(loaded) = try Record(row: row)
            \(property) = \(loaded)
        }
        """))
        // The values by key: the read side of `stored`, the write side of `update(with:)`
        var reads = ""
        var writes = ""
        for prop in properties {
            switch prop.kind {
            case .attribute:
                reads += "        case \"\(prop.storageName)\": return \(property).\(prop.storageName)\n"
                writes += "        case \"\(prop.storageName)\": \(property).\(prop.storageName) = \(module).StorageValues.convert(value, like: \(property).\(prop.storageName))\n"
            case .toOne(let target):
                reads += "        case \"\(prop.storageName)\": return DatabaseKit.StoredAccessor.readUnfiltered(graph.toOne(\(target).self, id: \(property).\(prop.storageName)))\n"
                writes += "        case \"\(prop.storageName)\": \(property).\(prop.storageName) = \(module).StorageValues.identifier(of: value, like: \(property).\(prop.storageName))\n"
            case .toMany(let element):
                reads += "        case \"\(prop.storageName)\": return DatabaseKit.StoredAccessor.readUnfiltered(graph.toMany(\(typeName).\(StorageExpansion.relationProperty(prop.domainName)), of: self))\n"
                writes += "        case \"\(prop.storageName)\": try? graph.setToMany(\(typeName).\(StorageExpansion.relationProperty(prop.domainName)), of: self, targets: \(module).StorageValues.entities(value) as [\(element)])\n"
            }
        }
        if let typeColumn, !isSubEntity {
            reads += "        case \"\(typeColumn)\": return \(property).\(typeColumn)\n"
            writes += "        case \"\(typeColumn)\": \(property).\(typeColumn) = \(module).StorageValues.convert(value, like: \(property).\(typeColumn))\n"
        }
        declarations.append(DeclSyntax(stringLiteral: """
        \(access)override func storageValue(forKey key: String) -> Any? {
            switch key {
        \(reads)        default: return super.storageValue(forKey: key)
            }
        }
        """))
        declarations.append(DeclSyntax(stringLiteral: """
        @discardableResult
        \(access)override func setStorageValue(_ value: Any?, forKey key: String) -> Bool {
            switch key {
        \(writes)        default: return super.setStorageValue(value, forKey: key)
            }
            return true
        }
        """))
        return declarations
    }

    /// One property per column, named as the storage and reading the record: what the accessors
    /// `@Attribute` and `@Relationship` generate read and write, the same as a Core Data
    /// entity's `@NSManaged` storage. A to-one forwards the related object, a to-many the
    /// targets the graph finds.
    private func renderForwarding() -> [DeclSyntax] {
        let storageAccess = isStoragePrivate ? "private " : nil
        return properties.map { property in
            let access = storageAccess ?? property.access
            switch property.kind {
            case .attribute:
                return DeclSyntax(stringLiteral: """
                /// The column `\(property.storageName)` of the record, generated by `@Entity`: what the accessors read.
                \(access)var \(property.storageName): \(property.storageType ?? "Any?") {
                    get { \(recordProperty).\(property.storageName) }
                    set { \(recordProperty).\(property.storageName) = newValue }
                }
                """)
            case .toOne(let target):
                // A one-to-one (`inverseKey:` on a to-one): both columns kept in step, as Core Data keeps
                // its inverses — the former target and the new target's former owner detached.
                if case .inverseKey(let inverse)? = property.toManyKind {
                    return DeclSyntax(stringLiteral: """
                    /// The object the column `\(property.storageName)` names, generated by `@Entity`: what the accessors read.
                    /// Setting it sets the target's `\(inverse)` too.
                    \(access)var \(property.storageName): \(target)? {
                        get { graph.toOne(\(target).self, id: \(recordProperty).\(property.storageName)) }
                        set {
                            let former = graph.toOne(\(target).self, id: \(recordProperty).\(property.storageName))
                            if former !== newValue {
                                former?.setStorageValue(nil, forKey: "\(inverse)")
                                if let newValue {
                                    (newValue.storageValue(forKey: "\(inverse)") as? \(module).DatabaseEntity)?.setStorageValue(nil, forKey: "\(property.storageName)")
                                    newValue.setStorageValue(self, forKey: "\(inverse)")
                                }
                            }
                            \(recordProperty).\(property.storageName) = newValue?.id
                        }
                    }
                    """)
                }
                return DeclSyntax(stringLiteral: """
                /// The object the column `\(property.storageName)` names, generated by `@Entity`: what the accessors read.
                \(access)var \(property.storageName): \(target)? {
                    get { graph.toOne(\(target).self, id: \(recordProperty).\(property.storageName)) }
                    set { \(recordProperty).\(property.storageName) = newValue?.id }
                }
                """)
            case .toMany(let element):
                let relation = "\(typeName).\(StorageExpansion.relationProperty(property.domainName))"
                return DeclSyntax(stringLiteral: """
                /// The targets of `\(property.domainName)`, generated by `@Entity`: what the accessors read.
                \(access)var \(property.storageName): [\(element)] {
                    get { graph.toMany(\(relation), of: self) }
                    set { try? graph.setToMany(\(relation), of: self, targets: newValue) }
                }
                """)
            }
        }
    }

    /// The class members `DatabaseEntity` declares, overridden: the table, the identifier column,
    /// the hierarchy's type column and value, the schema's definitions, the relationships.
    private func renderEntityStatics() -> [DeclSyntax] {
        var declarations: [DeclSyntax] = []
        switch shape {
        case .finalRoot, .openRoot:
            declarations.append(DeclSyntax(stringLiteral: """
            /// The table of `\(typeName)`, generated by `@Entity`.
            \(access)override class var tableName: String {
                "\(tableName ?? typeName)"
            }
            """))
            if let typeColumn {
                declarations.append(DeclSyntax(stringLiteral: """
                /// The column telling the entities of the hierarchy apart, generated by `@Entity`.
                \(access)override class var typeColumn: String? {
                    "\(typeColumn)"
                }
                """))
            }
            if shape == .openRoot {
                declarations.append(DeclSyntax(stringLiteral: """
                /// The parent entity of `\(typeName)`, none: the root of its hierarchy, generated by `@Entity`.
                \(access)override class var parentEntityType: \(module).DatabaseEntity.Type? {
                    nil
                }
                """))
            }
            if !declaresIDKey, let id = properties.first(where: { $0.domainName == "id" }) {
                declarations.append(DeclSyntax(stringLiteral: """
                /// The column storing the identifier, generated by `@Entity`.
                \(access)override class var idKey: String {
                    "\(id.storageName)"
                }
                """))
            }
        case .subEntity(let parent):
            declarations.append(DeclSyntax(stringLiteral: """
            /// The parent entity of `\(typeName)`, generated by `@Entity`.
            \(access)override class var parentEntityType: \(module).DatabaseEntity.Type? {
                \(parent).self
            }
            """))
        }
        if let typeValue {
            declarations.append(DeclSyntax(stringLiteral: """
            /// The value of the type column for `\(typeName)`, generated by `@Entity`.
            \(access)override class var typeValue: String {
                "\(typeValue)"
            }
            """))
        } else if isSubEntity || shape == .openRoot {
            // In a hierarchy the type value is read on the dynamic type: the class name
            declarations.append(DeclSyntax(stringLiteral: """
            /// The value of the type column for `\(typeName)`, generated by `@Entity`.
            \(access)override class var typeValue: String {
                "\(typeName)"
            }
            """))
        }
        if isAbstract {
            declarations.append(DeclSyntax(stringLiteral: """
            /// `\(typeName)` is abstract: only its sub-entities have objects, generated by `@Entity`.
            \(access)override class var isAbstract: Bool {
                true
            }
            """))
        } else if shape == .openRoot || isSubEntity {
            declarations.append(DeclSyntax(stringLiteral: """
            /// Whether `\(typeName)` is abstract, generated by `@Entity`.
            \(access)override class var isAbstract: Bool {
                false
            }
            """))
        }
        declarations.append(DeclSyntax(stringLiteral: """
        /// The columns `\(typeName)` declares itself, for the schema, generated by `@Entity`.
        \(access)override class var ownColumnDefinitions: [\(module).ColumnDefinition] {
            Record.columnDefinitions
        }
        """))
        let joins = properties.compactMap { property -> String? in
            guard case .toMany = property.kind else { return nil }
            return "\(typeName).\(StorageExpansion.relationProperty(property.domainName)).joinTableDefinition"
        }
        let relations = properties.compactMap { property -> String? in
            guard case .toMany = property.kind else { return nil }
            return "\"\(property.storageName)\": \(typeName).\(StorageExpansion.relationProperty(property.domainName))"
        }
        if !relations.isEmpty {
            let superRelations = isSubEntity ? "super.toManyRelations.merging(" : ""
            let superRelationsEnd = isSubEntity ? ") { _, own in own }" : ""
            declarations.append(DeclSyntax(stringLiteral: """
            /// The to-many relationships of `\(typeName)` by storage key, for the queries, generated by `@Entity`.
            \(access)override class var toManyRelations: [String: any \(module).AnyToManyRelation] {
                \(superRelations)[\(relations.joined(separator: ", "))]\(superRelationsEnd)
            }
            """))
        }
        if !joins.isEmpty || isSubEntity || shape == .openRoot {
            let superJoins = isSubEntity ? "super.joinTableDefinitions + " : ""
            declarations.append(DeclSyntax(stringLiteral: """
            /// The join tables of the many-to-many relationships of `\(typeName)`, for the schema, generated by `@Entity`.
            \(access)override class var joinTableDefinitions: [\(module).JoinTableDefinition] {
                \(superJoins)[\(joins.joined(separator: ", "))].compactMap { $0 }
            }
            """))
        }
        return declarations
    }

    /// One static relationship per to-many property: how the graph finds its targets.
    private func renderRelations() -> [DeclSyntax] {
        properties.compactMap { property in
            guard case .toMany(let element) = property.kind, let toManyKind = property.toManyKind else { return nil }
            let ordering = property.orderedBy.map { ", orderedBy: \($0)" } ?? ""
            let definition: String
            switch toManyKind {
            case .inverse(let target, let inverseProperty):
                definition = "\(module).ToManyRelation<\(typeName), \(element)>(name: \"\(property.domainName)\", inverse: \(target).Columns.\(inverseProperty).key\(ordering))"
            case .inverseKey(let column):
                definition = "\(module).ToManyRelation<\(typeName), \(element)>(name: \"\(property.domainName)\", inverse: \"\(column)\"\(ordering))"
            case .join(let table, let ownerKey, let targetKey):
                let owner = ownerKey.map { ", ownerKey: \"\($0)\"" } ?? ""
                let targetKeyArgument = targetKey.map { ", targetKey: \"\($0)\"" } ?? ""
                // Derived: the table named after the entity and the property
                let tableName = table ?? "\(typeName)_\(property.domainName)"
                definition = "\(module).ToManyRelation<\(typeName), \(element)>(name: \"\(property.domainName)\", join: \"\(tableName)\"\(owner)\(targetKeyArgument)\(ordering))"
            }
            return DeclSyntax(stringLiteral: """
            /// How the `\(property.domainName)` of a `\(typeName)` are found, generated by `@Entity`.
            \(access)static let \(StorageExpansion.relationProperty(property.domainName)) = \(definition)
            """)
        }
    }


    //-------------------
    // MARK: Core Data storage
    //-------------------

    /// A read-only domain accessor over hand-written storage (Core Data).
    private func renderAccessor(_ property: Property) -> DeclSyntax {
        let type: String
        let body: String
        let defaultDoc: String
        switch property.kind {
        case .attribute:
            type = property.storageType ?? "Any?"
            body = property.storageName
            defaultDoc = "/// The value of `\(property.storageName)`.\n"
        case .toOne(let target):
            type = "\(target)?"
            body = "DatabaseKit.StoredAccessor.read(\(property.storageName))"
            defaultDoc = "/// The value of `\(property.storageName)`, `nil` when it is a zombie or filtered out.\n"
        case .toMany(let element):
            type = "[\(element)]"
            body = "DatabaseKit.StoredAccessor.read(\(property.storageName))"
            defaultDoc = "/// The objects of `\(property.storageName)`, zombies and filtered out objects removed.\n"
        }
        let docLines = property.docCommentLines.isEmpty ? defaultDoc : doc(property.docCommentLines, indent: "")
        // An `AccessObserving` entity is told of the read; a hand-written `Columns` may lack the column.
        let getter = handWrittenTypes.contains("Columns")
            ? body
            : "\(StorageExpansion.willAccess(property.domainName))\n    return \(body)"
        return DeclSyntax(stringLiteral: """
        \(docLines)\(access)var \(property.domainName): \(type) {
            \(getter)
        }
        """)
    }


    //-------------------
    // MARK: Common members
    //-------------------

    private func renderQuery() -> DeclSyntax {
        let queryType = memberType("Query")
        var members = ""
        for property in properties where !property.isSoftDeletionMark {
            let docLines = doc(property.docCommentLines, indent: "    ")
            switch property.kind {
            case .attribute(let exposedType):
                let encodedMatch = property.coder.map { "match.encoded(by: \($0).self)" } ?? "match"
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ match: DatabaseKit.Match<\(exposedType)>) -> \(queryType) {
                        .init(.match("\(property.storageName)", \(encodedMatch)))
                    }
                """ + "\n"
                // A value that can't be compared has no equality member, only the matches that
                // need no comparison (`.isNil`).
                guard property.isComparable else { continue }
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ value: \(exposedType)) -> \(queryType) {
                        .\(property.domainName)(.equal(value))
                    }
                """ + "\n"
            case .toOne(let target):
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ match: DatabaseKit.Match<\(target)?>) -> \(queryType) {
                        .init(.match("\(property.storageName)", match))
                    }
                \(docLines)    \(access)static func \(property.domainName)(_ target: \(target)?) -> \(queryType) {
                        .\(property.domainName)(.equal(target))
                    }
                \(docLines)    \(access)static func \(property.domainName)(_ query: \(target).Query) -> \(queryType) {
                        .init(.relation("\(property.storageName)", \(target).self, query.expression))
                    }
                """ + "\n"
            case .toMany(let element):
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ match: DatabaseKit.CollectionMatch<\(element)>) -> \(queryType) {
                        .init(.collection("\(property.storageName)", match))
                    }
                """ + "\n"
            }
        }
        return DeclSyntax(stringLiteral: """
        /// The typed predicate of `\(typeName)`, generated by `@Entity`.
        \(typeOpening("Query", conformance: "DatabaseKit.DatabaseQuery") { initModifier in """
            \(access)let expression: DatabaseKit.QueryExpression<\(typeName)>
            \(access)\(initModifier)init(_ expression: DatabaseKit.QueryExpression<\(typeName)>) {
                self.expression = expression
            }
        """ + "\n" })\(members)}
        """)
    }

    private func renderSort() -> DeclSyntax {
        var members = ""
        for property in properties {
            // Ordering a coded column would order its encoding; a value holding `Any` has no order.
            guard case .attribute = property.kind, property.coder == nil, property.isComparable else { continue }
            let docLines = doc(property.docCommentLines, indent: "    ")
            members += """
            \(docLines)    \(access)static var \(property.domainName): \(memberType("Sort")) {
                    .init(key: "\(property.storageName)")
                }
            """ + "\n"
        }
        return DeclSyntax(stringLiteral: """
        /// The typed sort descriptor of `\(typeName)`, generated by `@Entity`.
        \(typeOpening("Sort", conformance: "DatabaseKit.DatabaseSort") { initModifier in """
            \(access)let expression: DatabaseKit.SortExpression<\(typeName)>
            \(access)\(initModifier)init(_ expression: DatabaseKit.SortExpression<\(typeName)>) {
                self.expression = expression
            }
        """ + "\n" })\(members)}
        """)
    }

    /// Whether an attribute's exposed value has a stored form for `nil`: an optional exposed over
    /// a non-optional column has none, unless the column type stores its absence as a value.
    private func hasStoredFormForNil(_ property: Property, exposedType: String) -> Bool {
        guard let storageType = property.storageType else { return true }
        if TypeSyntax(stringLiteral: exposedType).optionalWrappedType != nil,
           TypeSyntax(stringLiteral: storageType).optionalWrappedType == nil,
           !storageType.hasSuffix(".OptionalStoredColumn") {
            return false
        }
        return true
    }

    private func renderAttributeAssignment() -> DeclSyntax {
        let attributeType = memberType("AttributeAssignment")
        var members = ""
        for property in properties {
            guard case .attribute(let exposedType) = property.kind, let storageType = property.storageType,
                  !["storageKey", "storageValue"].contains(property.domainName) else { continue }
            // A column stored in another form also takes its stored value as is: a sync
            // recopying the server's value keeps what this version wouldn't decode.
            if storageType != exposedType {
                members += """
                    /// The stored form of `\(property.domainName)`, written as is.
                    \(access)static func \(property.domainName)(stored value: \(storageType)) -> \(attributeType) {
                        .init(storageKey: "\(property.storageName)", storageValue: value)
                    }
                """ + "\n"
            }
            if let coder = property.coder {
                let docLines = doc(property.docCommentLines, indent: "    ")
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ value: \(exposedType)) -> \(attributeType) {
                        .init(storageKey: "\(property.storageName)", storageValue: \(coder).encode(value))
                    }
                """ + "\n"
                continue
            }
            guard hasStoredFormForNil(property, exposedType: exposedType) else { continue }
            // A value that can't be nil is encoded to the wrapped column type: coercing to the
            // optional would match both the plain and the optional overloads of `write`.
            let storage = TypeSyntax(stringLiteral: storageType)
            let coercion = TypeSyntax(stringLiteral: exposedType).optionalWrappedType == nil
                ? (storage.optionalWrappedType?.trimmedDescription ?? storageType)
                : storageType
            let docLines = doc(property.docCommentLines, indent: "    ")
            members += """
            \(docLines)    \(access)static func \(property.domainName)(_ value: \(exposedType)) -> \(attributeType) {
                    .init(storageKey: "\(property.storageName)", storageValue: DatabaseKit.StoredAccessor.write(value) as \(coercion))
                }
            """ + "\n"
        }
        return DeclSyntax(stringLiteral: """
        /// The typed attribute values of `\(typeName)`, for batch requests too, generated by `@Entity`.
        \(typeOpening("AttributeAssignment", conformance: "DatabaseKit.EntityAttributeAssignment") { initModifier in """
            \(access)typealias Root = \(typeName)
            \(access)let storageKey: String
            \(access)let storageValue: Any?
            \(access)\(initModifier)init(storageKey: String, storageValue: Any?) {
                self.storageKey = storageKey
                self.storageValue = storageValue
            }
        """ + "\n" })\(members)}
        """)
    }

    private func renderAssignment() -> DeclSyntax {
        let assignmentType = memberType("Assignment")
        var members = ""
        for property in properties {
            let docLines = doc(property.docCommentLines, indent: "    ")
            let key = property.storageName
            switch property.kind {
            case .attribute(let exposedType):
                guard !["storageKey", "storageValue"].contains(property.domainName), let storageType = property.storageType else { continue }
                // Every attribute assignment, forwarded: the same rules decide which exist.
                if storageType != exposedType {
                    members += """
                        /// The stored form of `\(property.domainName)`, written as is.
                        \(access)static func \(property.domainName)(stored value: \(storageType)) -> \(assignmentType) {
                            .init(AttributeAssignment.\(property.domainName)(stored: value))
                        }
                    """ + "\n"
                }
                if property.coder == nil, !hasStoredFormForNil(property, exposedType: exposedType) {
                    continue
                }
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ value: \(exposedType)) -> \(assignmentType) {
                        .init(AttributeAssignment.\(property.domainName)(value))
                    }
                """ + "\n"
            case .toOne(let target):
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ target: \(target)?) -> \(assignmentType) {
                        .init(storageKey: "\(key)", storageValue: target)
                    }
                """ + "\n"
            case .toMany(let element):
                // The set Core Data keeps; the GRDB graph takes it too
                members += """
                \(docLines)    \(access)static func \(property.domainName)(_ targets: [\(element)]) -> \(assignmentType) {
                        .init(storageKey: "\(key)", storageValue: Set(targets))
                    }
                """ + "\n"
            }
        }
        return DeclSyntax(stringLiteral: """
        /// The typed attribute and relationship values of `\(typeName)` written on one object, generated by `@Entity`.
        \(typeOpening("Assignment", conformance: "DatabaseKit.EntityAssignment") { initModifier in """
            \(access)typealias Root = \(typeName)
            \(access)let storageKey: String
            \(access)let storageValue: Any?
            \(access)\(initModifier)init(storageKey: String, storageValue: Any?) {
                self.storageKey = storageKey
                self.storageValue = storageValue
            }
        """ + "\n" })\(members)}
        """)
    }

    /// The type of a column as `Column` and `StoredValues` carry it: the storage type — the
    /// related object or set for Core Data, the identifier for GRDB — `[Target]` for a GRDB
    /// to-many.
    private func columnType(_ property: Property) -> String {
        if case .toMany(let element) = property.kind, property.storageType == nil {
            return "[\(element)]"
        }
        return property.storageType ?? "Any?"
    }

    private func renderColumns() -> DeclSyntax {
        var members = ""
        for property in properties {
            let defaultDoc: String
            switch property.kind {
            case .attribute:
                defaultDoc = "    /// The stored form of `\(property.domainName)`.\n"
            case .toOne, .toMany:
                defaultDoc = "    /// The `\(property.domainName)` relationship.\n"
            }
            let docLines = property.docCommentLines.isEmpty
                ? defaultDoc
                : doc(property.docCommentLines, indent: "    ")
            members += """
            \(docLines)    \(access)static var \(property.domainName): DatabaseKit.Column<\(typeName), \(columnType(property))> {
                    .init(key: "\(property.storageName)")
                }
            """ + "\n"
        }
        // Every column, the parent's included, as key paths into these `Columns`. An open class can't
        // list key paths rooted at `Self`: it lists them for any subclass of its `Columns` instead
        // (`columns(of:)`), which a sub-entity's extends, and a final one returns as `allColumns`.
        let listDoc = "/// Every column of `\(typeName)`, its parent's included, generated by `@Entity`."
        let ownKeyPaths = properties.map { "\\C.Type.\($0.domainName)" }.joined(separator: ", ")
        let allColumns = """
            \(listDoc)
            \(access)static var allColumns: [PartialKeyPath<Columns.Type>] {
                columns(of: Columns.self)
            }
        """ + "\n"
        let opening: String
        switch shape {
        case .finalRoot:
            opening = "\(access)enum Columns: DatabaseKit.ColumnListing {"
            members += """
                \(listDoc)
                \(access)static var allColumns: [PartialKeyPath<Columns.Type>] {
                    [\(properties.map { "\\.\($0.domainName)" }.joined(separator: ", "))]
                }
            """ + "\n"
        case .openRoot:
            opening = "\(classAccess)class Columns {"
            members += """
                /// The columns of `\(typeName)`, as key paths into a sub-entity's `Columns`, generated by `@Entity`.
                \(access)static func columns<C: Columns>(of type: C.Type) -> [PartialKeyPath<C.Type>] {
                    [\(ownKeyPaths)]
                }
            """ + "\n"
        case .subEntity(let parent):
            opening = isFinal
                ? "\(access)final class Columns: \(parent).Columns, DatabaseKit.ColumnListing {"
                : "\(classAccess)class Columns: \(parent).Columns {"
            members += """
                /// The columns of `\(typeName)`, its parent's included, as key paths into a sub-entity's `Columns`, generated by `@Entity`.
                \(access)static func columns<C: Columns>(of type: C.Type) -> [PartialKeyPath<C.Type>] {
                    \(parent).Columns.columns(of: type) + [\(ownKeyPaths)]
                }
            """ + "\n"
            if isFinal {
                members += allColumns
            }
        }
        return DeclSyntax(stringLiteral: """
        /// The attributes and relationships of `\(typeName)` in their stored form, generated by `@Entity`.
        \(opening)
        \(members)}
        """)
    }

    /// The read side of the stored-form assignments: `object.stored.kind` is the raw value of a
    /// coded or defaulted column, `object.stored.cue` the relationship as the engine holds it
    /// (the object for Core Data, zombie or not; the identifier for GRDB) — the code that copies
    /// or compares stored values as is reads these.
    private func renderStoredValues() -> [DeclSyntax] {
        var members = ""
        for property in properties {
            let defaultDoc: String
            switch (property.kind, store) {
            case (.attribute, _):
                defaultDoc = "    /// The stored form of `\(property.domainName)`.\n"
            case (.toOne, .coreData):
                defaultDoc = "    /// The `\(property.domainName)` relationship as stored, zombies included.\n"
            case (.toOne, _):
                defaultDoc = "    /// The identifier the `\(property.domainName)` column holds.\n"
            case (.toMany, _):
                defaultDoc = "    /// The `\(property.domainName)` relationship as stored, zombies included.\n"
            }
            let docLines = property.docCommentLines.isEmpty
                ? defaultDoc
                : doc(property.docCommentLines, indent: "    ")
            // A sub-entity's values read its own storage on the object its parent holds.
            let object = if case .subEntity = shape { "unsafeDowncast(object, to: \(typeName).self)" } else { "object" }
            let body: String
            switch store {
            case .coreData:
                body = "\(object).\(property.storageName)"
            case .grdb, .automatic:
                if case .toMany = property.kind {
                    body = "DatabaseKit.StoredAccessor.readUnfiltered(\(object).graph.toMany(\(typeName).\(StorageExpansion.relationProperty(property.domainName)), of: \(object)))"
                } else {
                    body = "\(object).\(recordProperty).\(property.storageName)"
                }
            }
            members += """
            \(docLines)    \(access)var \(property.domainName): \(columnType(property)) {
                    \(body)
                }
            """ + "\n"
        }
        let storedDoc = "/// The attributes and relationships as stored, for the code that copies or compares them as is."
        let relationshipDoc = store == .coreData ? "a relationship as Core Data holds it" : "the identifier a relationship column holds"
        let typeDoc = """
        /// The attributes and relationships of `\(typeName)` as stored, generated by `@Entity`: the raw
        /// value of a coded or defaulted column, \(relationshipDoc).
        """
        switch shape {
        case .finalRoot:
            return [
                DeclSyntax(stringLiteral: """
                \(typeDoc)
                \(access)struct StoredValues {
                    /// The object read.
                    let object: \(typeName)
                \(members)}
                """),
                DeclSyntax(stringLiteral: """
                \(storedDoc)
                \(access)var stored: StoredValues {
                    StoredValues(object: self)
                }
                """),
            ]
        case .openRoot:
            // A class, so that a sub-entity's values inherit these and `stored` is overridden
            // with the sub-entity's.
            return [
                DeclSyntax(stringLiteral: """
                \(typeDoc)
                \(classAccess)class StoredValues {
                    /// The object read.
                    \(access)let object: \(typeName)
                    \(access)init(object: \(typeName)) {
                        self.object = object
                    }
                \(members)}
                """),
                DeclSyntax(stringLiteral: """
                \(storedDoc)
                \(access)var stored: StoredValues {
                    StoredValues(object: self)
                }
                """),
            ]
        case .subEntity(let parent):
            return [
                DeclSyntax(stringLiteral: """
                /// The attributes and relationships of `\(typeName)` as stored, its parent's included, generated by `@Entity`.
                \(isFinal ? "\(access)final " : classAccess)class StoredValues: \(parent).StoredValues {
                \(members)}
                """),
                DeclSyntax(stringLiteral: """
                \(storedDoc)
                \(access)override var stored: StoredValues {
                    StoredValues(object: self)
                }
                """),
            ]
        }
    }

    /// The values of the columns of a fake object, for `FakeProviding`: one method per column,
    /// taking what `Assignment` takes, the value evaluated by `fake(id:_:in:)` only for a column
    /// its assignments leave out.
    ///
    /// A class at every shape, its methods returning `Self`: a sub-entity's inherits its parent's,
    /// and a parent's column set on it keeps the chain the sub-entity's.
    private func renderFaker() -> DeclSyntax {
        var members = ""
        /// One method, `label` being the assignment's argument label too (`stored`, or `_`).
        func method(_ property: Property, label: String, parameter: String, type: String, doc docLines: String) {
            let argument = label == "_" ? "\(parameter)()" : "\(label): \(parameter)()"
            members += """
            \(docLines)    \(access)func \(property.domainName)(\(label) \(parameter): @autoclosure @escaping () throws -> \(type)) -> Self {
                    provide("\(property.storageName)") { try \(typeName).Assignment.\(property.domainName)(\(argument)).storageValue }
                    return self
                }
            """ + "\n"
        }
        for property in properties {
            let docLines = property.docCommentLines.isEmpty
                ? "    /// The fake value of `\(property.domainName)`.\n"
                : doc(property.docCommentLines, indent: "    ")
            switch property.kind {
            case .attribute(let exposedType):
                // The same rules as `Assignment`, which the methods write through.
                guard !["storageKey", "storageValue"].contains(property.domainName), let storageType = property.storageType else { continue }
                if storageType != exposedType {
                    method(property, label: "stored", parameter: "value", type: storageType,
                           doc: "    /// The stored form of `\(property.domainName)`, written as is.\n")
                }
                if property.coder == nil, !hasStoredFormForNil(property, exposedType: exposedType) {
                    continue
                }
                method(property, label: "_", parameter: "value", type: exposedType, doc: docLines)
            case .toOne(let target):
                method(property, label: "_", parameter: "target", type: "\(target)?", doc: docLines)
            case .toMany(let element):
                method(property, label: "_", parameter: "targets", type: "[\(element)]", doc: docLines)
            }
        }
        let opening: String
        switch shape {
        case .finalRoot:
            opening = "\(access)final class Faker: DatabaseKit.EntityFaker {"
        case .openRoot:
            opening = "\(classAccess)class Faker: DatabaseKit.EntityFaker {"
        case .subEntity(let parent):
            opening = "\(isFinal ? "\(access)final " : classAccess)class Faker: \(parent).Faker {"
        }
        return DeclSyntax(stringLiteral: """
        /// The values of the columns of a fake `\(typeName)`, its parent's included, for `FakeProviding`, generated by `@Entity`.
        \(opening)
        \(members)}
        """)
    }

    /// The entry points of a sub-entity taking its own `Query`, `Sort` and assignments, so that
    /// their members resolve by implicit member: `Lens.fetch(matching: [.mount("PL")], in:)`.
    ///
    /// The conformance belongs to the root, whose APIs take the root's types: each entry point
    /// upcasts the sub-entity's values (`Lens.Query` inherits `Asset.Query`) and calls them. Being
    /// declared on the sub-entity, they are preferred to the root's, and a sub-entity's to its
    /// parent's, the most specific parameter type winning.
    private func renderSubEntityEntryPoints() -> [DeclSyntax] {
        let context = "\(module).DatabaseContext<Schema>"
        // Core Data runs these as batch requests, and feeds its `FetchController` with the requests
        let batch = store == .coreData ? " in a batch" : ""
        let controller = store == .coreData ? " and `FetchController`" : ""
        let queries = "queries as [RootEntity.Query]"
        let sorts = "sorts as [RootEntity.Sort]"
        var declarations: [String] = []
        if store == .coreData {
            declarations.append("""
            /// A fetch request on `\(typeName)`, filtered, sorted and limited, generated by `@Entity`.
            \(access)static func baseFetchRequest(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], limit: Int? = nil) -> \(module).EntityFetchRequest<\(typeName)> {
                baseFetchRequest(matching: \(queries), sortedBy: \(sorts), limit: limit)
            }
            """)
        }
        declarations += [
            """
            /// A typed request on `\(typeName)`, generated by `@Entity`: for `fetch(request:in:)`\(controller).
            \(access)static func request(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], limit: Int? = nil) -> DatabaseKit.Request<\(typeName)> {
                DatabaseKit.Request(matching: \(queries), sortedBy: \(sorts), limit: limit)
            }
            """,
            """
            /// The `\(typeName)` objects matching every query, sorted, generated by `@Entity`.
            \(access)static func fetch(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: \(context)) throws -> [\(typeName)] {
                try fetch(matching: \(queries), sortedBy: \(sorts), limit: limit, in: context)
            }
            """,
            """
            /// The `\(typeName)` objects matching the query, sorted, generated by `@Entity`.
            \(access)static func fetch(matching query: Query, sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: \(context)) throws -> [\(typeName)] {
                try fetch(matching: [query], sortedBy: sorts, limit: limit, in: context)
            }
            """,
            """
            /// The first `\(typeName)` matching every query, in the sort order, generated by `@Entity`.
            \(access)static func fetchFirst(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], in context: \(context)) throws -> \(typeName)? {
                try fetchFirst(matching: \(queries), sortedBy: \(sorts), in: context)
            }
            """,
            """
            /// The first `\(typeName)` matching the query, in the sort order, generated by `@Entity`.
            \(access)static func fetchFirst(matching query: Query, sortedBy sorts: [Sort] = [], in context: \(context)) throws -> \(typeName)? {
                try fetchFirst(matching: [query], sortedBy: sorts, in: context)
            }
            """,
            """
            /// How many `\(typeName)` objects match every query, generated by `@Entity`.
            \(access)static func count(matching queries: [Query] = [], in context: \(context)) throws -> Int {
                try count(matching: \(queries), in: context)
            }
            """,
            """
            /// How many `\(typeName)` objects match the query, generated by `@Entity`.
            \(access)static func count(matching query: Query, in context: \(context)) throws -> Int {
                try count(matching: [query], in: context)
            }
            """,
            """
            /// Whether a `\(typeName)` matches every query, generated by `@Entity`.
            \(access)static func exists(matching queries: [Query] = [], in context: \(context)) throws -> Bool {
                try exists(matching: \(queries), in: context)
            }
            """,
            """
            /// Whether a `\(typeName)` matches the query, generated by `@Entity`.
            \(access)static func exists(matching query: Query, in context: \(context)) throws -> Bool {
                try exists(matching: [query], in: context)
            }
            """,
            """
            /// The `\(typeName)` objects matching every query, an empty array when the fetch fails (logged), generated by `@Entity`.
            \(access)static func fetchOrEmpty(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: \(context)) -> [\(typeName)] {
                fetchOrEmpty(matching: \(queries), sortedBy: \(sorts), limit: limit, in: context)
            }
            """,
            """
            /// The `\(typeName)` objects matching the query, an empty array when the fetch fails (logged), generated by `@Entity`.
            \(access)static func fetchOrEmpty(matching query: Query, sortedBy sorts: [Sort] = [], limit: Int? = nil, in context: \(context)) -> [\(typeName)] {
                fetchOrEmpty(matching: [query], sortedBy: sorts, limit: limit, in: context)
            }
            """,
            """
            /// The first `\(typeName)` matching every query, `nil` when the fetch fails (logged), generated by `@Entity`.
            \(access)static func fetchFirstOrNil(matching queries: [Query] = [], sortedBy sorts: [Sort] = [], in context: \(context)) -> \(typeName)? {
                fetchFirstOrNil(matching: \(queries), sortedBy: \(sorts), in: context)
            }
            """,
            """
            /// The first `\(typeName)` matching the query, `nil` when the fetch fails (logged), generated by `@Entity`.
            \(access)static func fetchFirstOrNil(matching query: Query, sortedBy sorts: [Sort] = [], in context: \(context)) -> \(typeName)? {
                fetchFirstOrNil(matching: [query], sortedBy: sorts, in: context)
            }
            """,
            """
            /// Deletes the `\(typeName)` objects matching the query\(batch), generated by `@Entity`.
            \(access)static func deleteAll(matching query: Query = .all, in context: \(context)) throws {
                try deleteAll(matching: query as RootEntity.Query, in: context)
            }
            """,
            """
            /// Inserts `\(typeName)` objects\(batch), one row of assignments each, generated by `@Entity`.
            \(access)static func insert(_ rows: [[AttributeAssignment]], in context: \(context)) throws {
                try insert(rows.map { $0 as [RootEntity.AttributeAssignment] }, in: context)
            }
            """,
            """
            /// Sets values on the `\(typeName)` objects matching the query\(batch), generated by `@Entity`.
            \(access)static func update(matching query: Query, set assignments: [AttributeAssignment], in context: \(context)) throws {
                try update(matching: query as RootEntity.Query, set: assignments as [RootEntity.AttributeAssignment], in: context)
            }
            """,
            """
            /// Rewrites values on this object, generated by `@Entity`.
            \(access)func update(with assignments: [Assignment]) {
                update(with: assignments as [RootEntity.Assignment])
            }
            """,
        ]
        return declarations.map { DeclSyntax(stringLiteral: $0) }
    }

    private func renderField(_ property: Property) -> DeclSyntax {
        // The relationship fields are typed as the engine stores them: the Core Data set, the GRDB array
        let valueType: String
        switch property.kind {
        case .attribute, .toOne:
            valueType = property.matchType
        case .toMany:
            valueType = columnType(property)
        }
        let docLines = property.docCommentLines.isEmpty
            ? "/// The `\(property.domainName)` field, for the expression form of the queries.\n"
            : doc(property.docCommentLines, indent: "")
        return DeclSyntax(stringLiteral: """
        \(docLines)\(access)static var \(property.domainName): DatabaseKit.Field<\(typeName), \(valueType)> {
            .init(key: "\(property.storageName)")
        }
        """)
    }
}
