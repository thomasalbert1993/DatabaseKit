import CoreData
import DatabaseKitCoreData

/// The Core Data model of the shared entities, built in code: one table per entity, the
/// relationships declared both ways.
public enum PortableSchema: CoreDataSchema {
    public nonisolated(unsafe) static let model: NSManagedObjectModel = {
        let note = NSEntityDescription()
        note.name = "PortableNote"
        note.managedObjectClassName = NSStringFromClass(PortableNote.self)
        let tag = NSEntityDescription()
        tag.name = "PortableTag"
        tag.managedObjectClassName = NSStringFromClass(PortableTag.self)

        func attribute(_ name: String, _ type: NSAttributeType, optional: Bool = false) -> NSAttributeDescription {
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = optional
            return attribute
        }
        let noteTags = NSRelationshipDescription()
        noteTags.name = "r_tags"
        noteTags.destinationEntity = tag
        noteTags.isOptional = true
        let tagNote = NSRelationshipDescription()
        tagNote.name = "r_note"
        tagNote.destinationEntity = note
        tagNote.maxCount = 1
        tagNote.isOptional = true
        noteTags.inverseRelationship = tagNote
        tagNote.inverseRelationship = noteTags

        note.properties = [attribute("a_id", .stringAttributeType), attribute("a_text", .stringAttributeType), attribute("a_isPinned", .booleanAttributeType), noteTags]
        tag.properties = [attribute("a_id", .stringAttributeType), attribute("a_name", .stringAttributeType), tagNote]
        let model = NSManagedObjectModel()
        model.entities = [note, tag]
        return model
    }()
}
