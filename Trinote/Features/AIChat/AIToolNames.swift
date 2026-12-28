import Foundation

/// What the chat calls the tools a model uses, in Trilium's words. A tool this app doesn't know keeps its own name.
enum AIToolNames {
    static func title(for toolName: String) -> String {
        switch toolName {
        case "search_notes": String(localized: "Search notes", comment: "AI chat: name of a tool the model used")
        case "get_note": String(localized: "Get note", comment: "AI chat: name of a tool the model used")
        case "get_note_content": String(localized: "Get note content", comment: "AI chat: name of a tool the model used")
        case "set_note_content", "update_note_content": String(localized: "Rewrite note", comment: "AI chat: name of a tool the model used")
        case "edit_note_content": String(localized: "Edit note", comment: "AI chat: name of a tool the model used")
        case "append_to_note": String(localized: "Append to note", comment: "AI chat: name of a tool the model used")
        case "create_note": String(localized: "Create note", comment: "AI chat: name of a tool the model used")
        case "rename_note": String(localized: "Rename note", comment: "AI chat: name of a tool the model used")
        case "delete_note": String(localized: "Delete note", comment: "AI chat: name of a tool the model used")
        case "move_note": String(localized: "Move note", comment: "AI chat: name of a tool the model used")
        case "clone_note": String(localized: "Clone note", comment: "AI chat: name of a tool the model used")
        case "get_child_notes": String(localized: "Get child notes", comment: "AI chat: name of a tool the model used")
        case "get_subtree": String(localized: "Get subtree", comment: "AI chat: name of a tool the model used")
        case "get_attributes": String(localized: "Get attributes", comment: "AI chat: name of a tool the model used")
        case "get_attribute": String(localized: "Get attribute", comment: "AI chat: name of a tool the model used")
        case "set_attribute": String(localized: "Set attribute", comment: "AI chat: name of a tool the model used")
        case "add_attribute": String(localized: "Add attribute", comment: "AI chat: name of a tool the model used")
        case "delete_attribute": String(localized: "Delete attribute", comment: "AI chat: name of a tool the model used")
        case "get_attachment", "get_note_attachments": String(localized: "Get attachment", comment: "AI chat: name of a tool the model used")
        case "get_attachment_content": String(localized: "Read attachment content", comment: "AI chat: name of a tool the model used")
        case "read_note_data": String(localized: "Read structured note data", comment: "AI chat: name of a tool the model used")
        case "edit_note_data": String(localized: "Edit structured note data", comment: "AI chat: name of a tool the model used")
        case "load_skill": String(localized: "Load skill", comment: "AI chat: name of a tool the model used")
        case "web_search": String(localized: "Web search", comment: "AI chat options: let the model search the web")
        case "web_fetch", "read_web_page": String(localized: "Read web page", comment: "AI chat: name of a tool the model used")
        case "search_icons": String(localized: "Search icons", comment: "AI chat: name of a tool the model used")
        case "search_help": String(localized: "Search User Guide", comment: "AI chat: name of a tool the model used")
        case "get_help_toc": String(localized: "Get User Guide contents", comment: "AI chat: name of a tool the model used")
        case "get_reminder_settings": String(localized: "Get reminder settings", comment: "AI chat: name of a tool the model used")
        case "search_reminders": String(localized: "Search reminders", comment: "AI chat: name of a tool the model used")
        case "get_note_reminders": String(localized: "Get reminders of note", comment: "AI chat: name of a tool the model used")
        case "get_pending_reminders": String(localized: "Get pending reminders", comment: "AI chat: name of a tool the model used")
        case "create_reminder": String(localized: "Create reminder", comment: "AI chat: name of a tool the model used")
        case "create_event_reminder": String(localized: "Create event reminder", comment: "AI chat: name of a tool the model used")
        case "delete_reminder": String(localized: "Delete reminder", comment: "AI chat: name of a tool the model used")
        case "snooze_reminder": String(localized: "Snooze reminder", comment: "AI chat: name of a tool the model used")
        case "dismiss_reminder": String(localized: "Dismiss reminder", comment: "AI chat: name of a tool the model used")
        default: toolName
        }
    }
}
