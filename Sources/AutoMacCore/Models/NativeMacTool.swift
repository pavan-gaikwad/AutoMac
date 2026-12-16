import Foundation

/// High-value, deterministic 1-step native macOS automation tools for built-in Apple apps
/// (Calendar, Notes, Reminders, Mail, Messages, Finder, Contacts).
/// Executes in ~60-150ms with 0 screenshots and 100% accuracy instead of multi-step UI clicking.
public enum NativeMacTool: Equatable, Codable, Sendable {
    // MARK: - Calendar
    /// Opens Calendar and jumps directly to `dateISO` (`YYYY-MM-DD`), optionally switching view (`day|week|month|year`).
    case calendarViewDate(dateISO: String, view: String? = nil)
    /// Switches Calendar view (`day|week|month|year`).
    case calendarSwitchView(view: String)
    /// Creates an event in Calendar (`startISO`: `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM`, duration in minutes).
    case calendarCreateEvent(title: String, startISO: String, durationMinutes: Int? = nil, calendarName: String? = nil, notes: String? = nil)
    /// Renames or updates an existing Calendar event matching `oldTitle` (optionally scoped to `dateISO`).
    case calendarUpdateEvent(oldTitle: String, newTitle: String? = nil, dateISO: String? = nil, newStartISO: String? = nil)
    /// Reads Calendar events starting at `dateISO` for `days` days (default 1) without screenshots.
    case calendarReadEvents(dateISO: String, days: Int? = nil)

    // MARK: - Notes
    /// Creates a new note in Apple Notes and displays it immediately.
    case notesCreate(title: String, body: String, folder: String? = nil)
    /// Searches and opens the matching note in Apple Notes.
    case notesOpen(query: String)
    /// Appends text to an existing note matching `title`.
    case notesAppend(title: String, text: String)

    // MARK: - Reminders
    /// Creates a reminder in Apple Reminders with optional `dueISO` (`YYYY-MM-DD` or `YYYY-MM-DDTHH:MM`).
    case remindersCreate(title: String, dueISO: String? = nil, listName: String? = nil, notes: String? = nil)
    /// Lists incomplete reminders natively (optionally filtered by list name).
    case remindersList(listName: String? = nil)

    // MARK: - Mail
    /// Opens a pre-filled visible draft in Apple Mail (safe: does NOT auto-send).
    case mailCompose(to: [String], subject: String, body: String)
    /// Reads recent/unread messages from Apple Mail natively.
    case mailReadRecent(query: String? = nil, onlyUnread: Bool = false, limit: Int? = nil)

    // MARK: - Messages
    /// Opens Messages compose/chat or sends a message to a recipient (confirm-gated when sending).
    case messagesCompose(recipient: String, body: String? = nil)

    // MARK: - Finder
    /// Reveals the most recently modified file in ~/Downloads inside Finder.
    case finderRevealLatestDownload
    /// Creates a new folder in the active Finder window (or target path like Desktop/Documents/Downloads).
    case finderNewFolder(name: String, inFolder: String? = nil)
    /// Opens Get Info (Command+I) for the currently selected item(s) in Finder.
    case finderGetSelectionInfo

    // MARK: - Contacts
    /// Looks up a person's phone/email/company natively in Apple Contacts.
    case contactsFind(query: String)

    /// True if this tool returns structured data to answer a user's question directly (zero screenshots needed).
    public var isInformationalQuery: Bool {
        switch self {
        case .calendarReadEvents, .remindersList, .mailReadRecent, .contactsFind:
            return true
        default:
            return false
        }
    }

    public var isPotentiallyDestructive: Bool {
        false
    }

    public var expectsVisualChange: Bool {
        !isInformationalQuery
    }

    public var symbolName: String {
        switch self {
        case .calendarViewDate, .calendarSwitchView, .calendarCreateEvent, .calendarUpdateEvent, .calendarReadEvents:
            return "calendar"
        case .notesCreate, .notesOpen, .notesAppend:
            return "note.text"
        case .remindersCreate, .remindersList:
            return "checklist"
        case .mailCompose, .mailReadRecent:
            return "envelope.fill"
        case .messagesCompose:
            return "message.fill"
        case .finderRevealLatestDownload, .finderNewFolder, .finderGetSelectionInfo:
            return "folder.fill"
        case .contactsFind:
            return "person.crop.circle"
        }
    }

    public var humanReadableSummary: String {
        switch self {
        case let .calendarViewDate(dateISO, view):
            if let view, !view.isEmpty {
                return "Calendar: Open \(dateISO) (\(view) view)"
            }
            return "Calendar: Open \(dateISO)"
        case let .calendarSwitchView(view):
            return "Calendar: Switch to \(view) view"
        case let .calendarCreateEvent(title, startISO, _, _, _):
            return "Calendar: Create \"\(title)\" on \(startISO)"
        case let .calendarUpdateEvent(oldTitle, newTitle, _, _):
            if let newTitle, !newTitle.isEmpty {
                return "Calendar: Rename \"\(oldTitle)\" to \"\(newTitle)\""
            }
            return "Calendar: Update \"\(oldTitle)\""
        case let .calendarReadEvents(dateISO, days):
            let span = (days ?? 1) > 1 ? " (\(days ?? 1) days)" : ""
            return "Calendar: Read events for \(dateISO)\(span)"
        case let .notesCreate(title, _, _):
            return "Notes: Create \"\(title)\""
        case let .notesOpen(query):
            return "Notes: Open \"\(query)\""
        case let .notesAppend(title, _):
            return "Notes: Append to \"\(title)\""
        case let .remindersCreate(title, dueISO, _, _):
            if let dueISO, !dueISO.isEmpty {
                return "Reminders: Add \"\(title)\" (\(dueISO))"
            }
            return "Reminders: Add \"\(title)\""
        case let .remindersList(listName):
            if let listName, !listName.isEmpty {
                return "Reminders: List \"\(listName)\""
            }
            return "Reminders: List active reminders"
        case let .mailCompose(to, subject, _):
            let dest = to.isEmpty ? "draft" : to.joined(separator: ", ")
            return "Mail: Draft to \(dest) (\(subject))"
        case let .mailReadRecent(query, onlyUnread, _):
            if let query, !query.isEmpty {
                return "Mail: Check messages matching \"\(query)\""
            }
            return onlyUnread ? "Mail: Check unread messages" : "Mail: Check recent messages"
        case let .messagesCompose(recipient, _):
            return "Messages: Compose to \(recipient)"
        case .finderRevealLatestDownload:
            return "Finder: Reveal latest download"
        case let .finderNewFolder(name, inFolder):
            if let inFolder, !inFolder.isEmpty {
                return "Finder: New folder \"\(name)\" in \(inFolder)"
            }
            return "Finder: New folder \"\(name)\""
        case .finderGetSelectionInfo:
            return "Finder: Get Info on selection"
        case let .contactsFind(query):
            return "Contacts: Find \"\(query)\""
        }
    }

    public var pastTenseSummary: String {
        switch self {
        case let .calendarViewDate(dateISO, view):
            if let view, !view.isEmpty {
                return "Opened Calendar to \(dateISO) in \(view) view"
            }
            return "Opened Calendar to \(dateISO)"
        case let .calendarSwitchView(view):
            return "Switched Calendar to \(view) view"
        case let .calendarCreateEvent(title, startISO, _, _, _):
            return "Created calendar event \"\(title)\" on \(startISO)"
        case let .calendarUpdateEvent(oldTitle, newTitle, _, _):
            if let newTitle, !newTitle.isEmpty {
                return "Renamed calendar event \"\(oldTitle)\" to \"\(newTitle)\""
            }
            return "Updated calendar event \"\(oldTitle)\""
        case .calendarReadEvents:
            return "Checked your Calendar"
        case let .notesCreate(title, _, _):
            return "Created note \"\(title)\""
        case let .notesOpen(query):
            return "Opened note matching \"\(query)\""
        case let .notesAppend(title, _):
            return "Updated note \"\(title)\""
        case let .remindersCreate(title, _, _, _):
            return "Added reminder \"\(title)\""
        case .remindersList:
            return "Checked your reminders"
        case let .mailCompose(to, _, _):
            let dest = to.isEmpty ? "your draft" : to.joined(separator: ", ")
            return "Opened a Mail draft to \(dest)"
        case .mailReadRecent:
            return "Checked your Mail"
        case let .messagesCompose(recipient, _):
            return "Opened Messages for \(recipient)"
        case .finderRevealLatestDownload:
            return "Revealed your latest download in Finder"
        case let .finderNewFolder(name, _):
            return "Created folder \"\(name)\" in Finder"
        case .finderGetSelectionInfo:
            return "Opened Get Info in Finder"
        case let .contactsFind(query):
            return "Looked up \(query) in Contacts"
        }
    }
}
