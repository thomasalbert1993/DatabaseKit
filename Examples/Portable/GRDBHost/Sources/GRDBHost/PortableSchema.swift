import DatabaseKitGRDB

/// The tables of the shared entities, derived from them.
public enum PortableSchema: GRDBSchema {
    public static let entities: [DatabaseEntity.Type] = [PortableNote.self, PortableTag.self]
}
