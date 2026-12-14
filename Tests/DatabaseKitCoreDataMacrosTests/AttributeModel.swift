import CoreData
import DatabaseKitCoreData
import DatabaseKitCoreData

/// A schema whose entities declare their storage with `@Attribute` and `@Relationship` only.
enum AttributeSchema: CoreDataSchema {

    nonisolated(unsafe) static let model: NSManagedObjectModel = makeModel()

    private static func makeModel() -> NSManagedObjectModel {
        let shot = NSEntityDescription()
        shot.name = "Shot"
        shot.managedObjectClassName = NSStringFromClass(Shot.self)

        let reel = NSEntityDescription()
        reel.name = "Reel"
        reel.managedObjectClassName = NSStringFromClass(Reel.self)

        let shotReel = NSRelationshipDescription()
        shotReel.name = "r_reel"
        shotReel.destinationEntity = reel
        shotReel.maxCount = 1
        shotReel.isOptional = true
        shotReel.deleteRule = .nullifyDeleteRule

        let reelShots = NSRelationshipDescription()
        reelShots.name = "r_shots"
        reelShots.destinationEntity = shot
        reelShots.maxCount = 0
        reelShots.isOptional = true
        reelShots.deleteRule = .nullifyDeleteRule

        shotReel.inverseRelationship = reelShots
        reelShots.inverseRelationship = shotReel

        shot.properties = [
            attribute("a_id", .stringAttributeType),
            attribute("a_name", .stringAttributeType, defaultValue: ""),
            attribute("a_sortOrder", .integer32AttributeType, defaultValue: 0),
            attribute("a_kind", .stringAttributeType, defaultValue: Shot.Kind.wide.rawValue),
            attribute("a_status", .integer32AttributeType, defaultValue: 0),
            attribute("a_note", .stringAttributeType, optional: true),
            attribute("a_pinned", .booleanAttributeType, defaultValue: false),
            attribute("a_lens", .stringAttributeType, defaultValue: ""),
            attribute("a_backupKind", .stringAttributeType, optional: true),
            attribute("a_length", .stringAttributeType, optional: true),
            attribute("a_chain", .stringAttributeType, optional: true),
            attribute("a_meter", .integer32AttributeType, defaultValue: 0),
            attribute("a_priority", .integer64AttributeType, defaultValue: 0),
            attribute("a_memo", .stringAttributeType, optional: true),
            attribute("a_unit", .stringAttributeType, defaultValue: "a"),
            transformable("a_tags"),
            transformable("a_kinds"),
            transformable("a_labels"),
            transformable("a_extras"),
            transformable("a_framings"),
            transformable("a_angles"),
            transformable("a_framing"),
            transformable("a_rig"),
            transformable("a_units"),
            transformable("a_lengths"),
            shotReel
        ]
        reel.properties = [
            attribute("a_id", .stringAttributeType),
            attribute("a_title", .stringAttributeType, defaultValue: ""),
            reelShots
        ]

        let take = NSEntityDescription()
        take.name = "Take"
        take.managedObjectClassName = NSStringFromClass(Take.self)
        take.properties = [
            attribute("a_id", .stringAttributeType),
            attribute("a_mood", .stringAttributeType, defaultValue: ""),
        ]

        // Relationships without inverses, read through a property of their target.
        let clip = NSEntityDescription()
        clip.name = "Clip"
        clip.managedObjectClassName = NSStringFromClass(Clip.self)
        clip.properties = [
            attribute("a_id", .stringAttributeType),
            relationship("r_reel", to: reel, toMany: false),
            relationship("r_spare", to: reel, toMany: false),
            relationship("r_reels", to: reel, toMany: true)
        ]

        let model = NSManagedObjectModel()
        model.entities = [shot, reel, take, clip]
        return model
    }

    private static func relationship(_ name: String, to destination: NSEntityDescription, toMany: Bool) -> NSRelationshipDescription {
        let relationship = NSRelationshipDescription()
        relationship.name = name
        relationship.destinationEntity = destination
        relationship.maxCount = toMany ? 0 : 1
        relationship.isOptional = true
        relationship.deleteRule = .nullifyDeleteRule
        return relationship
    }

    private static func transformable(_ name: String) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = .transformableAttributeType
        attribute.valueTransformerName = NSValueTransformerName.secureUnarchiveFromDataTransformerName.rawValue
        attribute.isOptional = true
        return attribute
    }

    private static func attribute(_ name: String, _ type: NSAttributeType, optional: Bool = false, defaultValue: Any? = nil) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = optional
        attribute.defaultValue = defaultValue
        return attribute
    }
}

/// An entity whose every column is declared by a macro.
@objc(DatabaseKitCoreDataShot)
@Entity(store: .coreData, attributePrefix: "a_", relationshipPrefix: "r_")
final class Shot: NSManagedObject, IdentifiableDatabaseObject {

    typealias Schema = AttributeSchema

    static var idKey: String { "a_id" }

    /// A framing.
    enum Kind: String, Sendable {
        case wide, close
    }

    /// A progress state stored as an integer.
    enum Status: Int, Sendable {
        /// Stored in an `Int32` column rather than the raw value's `Int64`.
        typealias StoredColumn = Int32
        case none, ready, done
    }

    /// The identifier.
    @Attribute var id: String

    /// The shot name.
    @Attribute(access: .readWrite) var name: String

    /// The position in the reel.
    @Attribute("a_sortOrder", storeAs: Int32.self, access: .readWrite) var order: Int

    /// The framing.
    @Attribute(default: Kind.wide, access: .readWrite) var kind: Kind

    /// The progress.
    @Attribute(default: Status.none, access: .readWrite) var status: Status

    /// A lens.
    enum Lens: String, Sendable {
        case prime, zoom
    }

    /// The lens, `nil` when the column holds none: no assignment, `nil` has no stored form there.
    @Attribute(storeAs: String.self) var lens: Lens?

    /// A fallback framing over an optional column.
    @Attribute(storeAs: String?.self, default: Kind.close) var backupKind: Kind

    /// A length shown as "4. 2" (raw value) and stored as "4-2" (storage).
    struct Length: RawRepresentable, StorageConvertible, Hashable, Sendable {
        var bars: Int
        var beats: Int
        init(bars: Int, beats: Int) { self.bars = bars; self.beats = beats }
        var rawValue: String { "\(bars). \(beats)" }
        init?(rawValue: String) {
            let parts = rawValue.components(separatedBy: ". ").compactMap(Int.init)
            guard parts.count == 2 else { return nil }
            self.init(bars: parts[0], beats: parts[1])
        }
        var storage: String { "\(bars)-\(beats)" }
        static func decoded(from storage: String) -> Length? {
            let parts = storage.components(separatedBy: "-").compactMap(Int.init)
            guard parts.count == 2 else { return nil }
            return Length(bars: parts[0], beats: parts[1])
        }
    }

    /// The length, stored by its storage form rather than its raw value.
    @Attribute(access: .readWrite) var length: Length?

    /// Tags stored as raw values in a transformable array.
    @Attribute(access: .readWrite) var tags: [Kind]?

    /// Framings stored as raw values in a transformable set.
    @Attribute(access: .readWrite) var kinds: Set<Kind>?

    /// Labels in an optional column, empty for `nil`, without `storeAs` or `default:`.
    @Attribute(access: .readWrite) var labels: Set<String>

    /// Extra values in an optional column, empty for `nil`, without `storeAs` or `default:`.
    @Attribute(access: .readWrite) var extras: [String: String]

    /// Framings as raw values in an optional column, empty for `nil`, without `storeAs` or `default:`.
    @Attribute(access: .readWrite) var framings: [Kind]

    /// Angles as raw values in an optional set column, empty for `nil`, without `storeAs` or `default:`.
    @Attribute(access: .readWrite) var angles: Set<Kind>

    /// A framing move, coded as comma-joined raw values, `nil` when empty.
    @Attribute(coder: KindChainCoder.self, access: .readWrite) var chain: [Kind]

    /// A meter stored as a code, `0` for none, in a non-optional column.
    enum Meter: NilStorageConvertible, Sendable {
        case common, waltz
        static var nilStorage: Int32 { 0 }
        typealias OptionalStoredColumn = Int32
        static func decoded(from storage: Int32) -> Meter? {
            switch storage {
                case 1: .common
                case 2: .waltz
                default: nil
            }
        }
        var storage: Int32 { self == .common ? 1 : 2 }
    }

    /// The meter, `nil` stored as `0`.
    @Attribute(access: .readWrite) var meter: Meter?

    /// An urgency stored as its integer raw value, in the raw value's own width.
    enum Priority: Int, Sendable {
        case low, high
    }

    /// The urgency.
    @Attribute(default: Priority.low, access: .readWrite) var priority: Priority

    /// Lines of a memo, stored joined, empty when the column holds none.
    struct Memo: EmptyStorageConvertible, Equatable, Sendable {
        typealias StoredColumn = String?
        var lines: [String]
        init() { lines = [] }
        init(lines: [String]) { self.lines = lines }
        static func decoded(from storage: String) -> Memo? { Memo(lines: storage.isEmpty ? [] : storage.components(separatedBy: "|")) }
        var storage: String { lines.joined(separator: "|") }
    }

    /// The memo, empty for an empty column, without a `default:`.
    @Attribute(access: .readWrite) var memo: Memo

    /// A camera unit stored by its name, a listed name read as its shared instance and an unknown
    /// one as an unlisted unit.
    final class Unit: InfallibleStorageConvertible, Equatable, Sendable {
        static let a = Unit(name: "a", isListed: true)
        static let b = Unit(name: "b", isListed: true)
        let name: String
        let isListed: Bool
        init(name: String, isListed: Bool = false) {
            self.name = name
            self.isListed = isListed
        }
        static func decoded(from storage: String) -> Unit {
            [a, b].first { $0.name == storage } ?? Unit(name: storage)
        }
        var storage: String { name }
        static func == (lhs: Unit, rhs: Unit) -> Bool { lhs.name == rhs.name }
    }

    /// The unit, any stored name decoding, without a `default:`.
    @Attribute(access: .readWrite) var unit: Unit

    /// Backup units stored by their names in an optional column, empty for `nil`.
    @Attribute(access: .readWrite) var units: [Unit]

    /// Alternate lengths stored by their storage forms, not their raw values.
    @Attribute(access: .readWrite) var lengths: Set<Length>?

    /// A framing setup stored as a dictionary, the way a JSON value is.
    struct Setup: StorageConvertible, Equatable, Sendable {
        var focal: Int
        init(focal: Int) { self.focal = focal }
        static func decoded(from storage: [String: Any]) -> Setup? {
            (storage["focal"] as? Int).map(Setup.init(focal:))
        }
        var storage: [String: Any] { ["focal": focal] }
    }

    /// The setup: a dictionary of `Any` underneath, so no equality, no sort and no field.
    @Attribute("a_framing", storeAs: [String: Any]?.self, access: .readWrite) var setup: Setup?

    /// A camera rig stored as a dictionary, with no equality of its own.
    struct Rig: StorageConvertible, Sendable {
        var head: String
        init(head: String) { self.head = head }
        static func decoded(from storage: [String: Any]) -> Rig? {
            (storage["head"] as? String).map(Rig.init(head:))
        }
        var storage: [String: Any] { ["head": head] }
    }

    /// The rig: declared `.opaque`, its column type inferred, and `Rig` needs no `Equatable`.
    @Attribute(.opaque, "a_rig", access: .readWrite) var rig: Rig?

    /// A free note.
    @Attribute(access: .readWrite) var note: String?

    /// Whether the shot is pinned.
    @Attribute("a_pinned", access: .readWrite) var isPinned: Bool

    /// The reel, `nil` when it is a zombie.
    @Relationship(access: .readWrite) var reel: Reel?
}

/// Shots compare by their position in the reel: a reel declares its shots `.sorted`.
extension Shot: Comparable {

    static func < (lhs: Shot, rhs: Shot) -> Bool {
        lhs.order < rhs.order
    }
}

/// A reel of shots, recording the columns its accessors read.
@objc(DatabaseKitCoreDataReel)
@Entity(store: .coreData, attributePrefix: "a_", relationshipPrefix: "r_")
final class Reel: NSManagedObject, IdentifiableDatabaseObject, AccessObserving {

    typealias Schema = AttributeSchema

    static var idKey: String { "a_id" }

    /// The identifier.
    @Attribute var id: String

    /// The reel title.
    @Attribute(access: .readWrite) var title: String

    /// The shots in reel order, zombies removed.
    @Relationship(.sorted) var shots: [Shot]

    /// The first shot in reel order, typed loosely: clips read it through `\Reel.lead`.
    var lead: NSManagedObject? {
        shots.first
    }

    /// The columns read through the accessors, in order.
    var accessedColumns: [PartialKeyPath<Columns.Type>] = []

    func willAccess(_ column: PartialKeyPath<Columns.Type>) {
        accessedColumns.append(column)
    }
}

/// A take whose storage is private to its class body: everything else reads `stored`.
@objc(DatabaseKitCoreDataTake)
@Entity(store: .coreData, attributePrefix: "a_", relationshipPrefix: "r_", storageAccess: .private)
final class Take: NSManagedObject, IdentifiableDatabaseObject {

    typealias Schema = AttributeSchema

    static var idKey: String { "a_id" }

    /// How the take felt.
    enum Mood: String, Sendable {
        case calm, tense
    }

    /// The identifier.
    @Attribute var id: String

    /// The mood, calm when the column holds none or an unknown value.
    @Attribute(default: Mood.calm) var mood: Mood
}

/// A clip pointing at reels, exposing their lead shots: relationships read `through:` a key path.
@objc(DatabaseKitCoreDataClip)
@Entity(store: .coreData, attributePrefix: "a_", relationshipPrefix: "r_", storageAccess: .private)
final class Clip: NSManagedObject, IdentifiableDatabaseObject {

    typealias Schema = AttributeSchema

    static var idKey: String { "a_id" }

    /// The identifier.
    @Attribute(access: .readWrite) var id: String

    /// The lead shot of the reel.
    @Relationship("r_reel", through: \Reel.lead) var leadShot: Shot?

    /// The lead of the spare reel, exposed as a take: never one, so always `nil`.
    @Relationship("r_spare", through: \Reel.lead) var spareTake: Take?

    /// The lead shots of the reels, the reels without one left out.
    @Relationship("r_reels", through: \Reel.lead) var leadShots: [Shot]

    /// Points the clip at reels, the storage being private to the class.
    func point(at reel: Reel?, spare: Reel? = nil, reels: Set<Reel> = []) {
        r_reel = reel
        r_spare = spare
        r_reels = reels
    }
}

/// Codes a chain of framings as comma-joined raw values, an empty one as `nil`.
enum KindChainCoder: StorageCoder {

    static func decode(_ stored: String?) -> [Shot.Kind] {
        stored?.components(separatedBy: ",").compactMap(Shot.Kind.init(rawValue:)) ?? []
    }

    static func encode(_ value: [Shot.Kind]) -> String? {
        value.isEmpty ? nil : value.map(\.rawValue).joined(separator: ",")
    }
}
