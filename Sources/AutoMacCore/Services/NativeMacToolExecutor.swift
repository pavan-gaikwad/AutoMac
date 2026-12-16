import AppKit
import Foundation

/// Executes deterministic 1-step native macOS automation tools for built-in Apple apps
/// using locale-independent AppleScript and native `NSWorkspace` / `FileManager` APIs.
public enum NativeMacToolExecutor {
    public struct ParsedDateComponents: Equatable, Sendable {
        public let year: Int
        public let month: Int
        public let day: Int
        public let hour: Int
        public let minute: Int
        public let hasExplicitTime: Bool
    }

    public static func execute(_ tool: NativeMacTool) async -> ActionExecutionResult {
        switch tool {
        case let .calendarViewDate(dateISO, view):
            return await executeCalendarViewDate(dateISO: dateISO, view: view)
        case let .calendarSwitchView(view):
            return await executeCalendarSwitchView(view: view)
        case let .calendarCreateEvent(title, startISO, durationMinutes, calendarName, notes):
            return await executeCalendarCreateEvent(
                title: title,
                startISO: startISO,
                durationMinutes: durationMinutes ?? 60,
                calendarName: calendarName,
                notes: notes
            )
        case let .calendarUpdateEvent(oldTitle, newTitle, dateISO, newStartISO):
            return await executeCalendarUpdateEvent(
                oldTitle: oldTitle,
                newTitle: newTitle,
                dateISO: dateISO,
                newStartISO: newStartISO
            )
        case let .calendarReadEvents(dateISO, days):
            return await executeCalendarReadEvents(dateISO: dateISO, days: max(1, min(days ?? 1, 14)))
        case let .notesCreate(title, body, folder):
            return await executeNotesCreate(title: title, body: body, folder: folder)
        case let .notesOpen(query):
            return await executeNotesOpen(query: query)
        case let .notesAppend(title, text):
            return await executeNotesAppend(title: title, text: text)
        case let .remindersCreate(title, dueISO, listName, notes):
            return await executeRemindersCreate(title: title, dueISO: dueISO, listName: listName, notes: notes)
        case let .remindersList(listName):
            return await executeRemindersList(listName: listName)
        case let .mailCompose(to, subject, body):
            return await executeMailCompose(to: to, subject: subject, body: body)
        case let .mailReadRecent(query, onlyUnread, limit):
            return await executeMailReadRecent(query: query, onlyUnread: onlyUnread, limit: max(1, min(limit ?? 6, 12)))
        case let .messagesCompose(recipient, body):
            return await executeMessagesCompose(recipient: recipient, body: body)
        case .finderRevealLatestDownload:
            return await executeFinderRevealLatestDownload()
        case let .finderNewFolder(name, inFolder):
            return await executeFinderNewFolder(name: name, inFolder: inFolder)
        case .finderGetSelectionInfo:
            return await runAppleScript("""
            tell application "Finder"
                activate
                set sel to selection
                if (count of sel) is 0 then error "No items are selected in Finder."
                open information window of (item 1 of sel)
            end tell
            """, label: "Finder Get Info")
        case let .contactsFind(query):
            return await executeContactsFind(query: query)
        }
    }

    // MARK: - Locale-Independent ISO Date Parsing & AppleScript Date Builder

    /// Parses `"YYYY-MM-DD"` or `"YYYY-MM-DDTHH:MM"` (or `"YYYY-MM-DD HH:MM"`) into numeric components.
    public static func parseISODate(_ raw: String) -> ParsedDateComponents? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")
        let parts = normalized.split(separator: "T", maxSplits: 1)
        guard let datePart = parts.first else { return nil }
        let ymd = datePart.split(separator: "-")
        guard ymd.count == 3,
              let year = Int(ymd[0]), (1970...2100).contains(year),
              let month = Int(ymd[1]), (1...12).contains(month),
              let day = Int(ymd[2]), (1...31).contains(day) else {
            return nil
        }
        var hour = 9
        var minute = 0
        var hasTime = false
        if parts.count == 2 {
            let hm = parts[1].prefix(5).split(separator: ":")
            if hm.count >= 2, let h = Int(hm[0]), let m = Int(hm[1]), (0...23).contains(h), (0...59).contains(m) {
                hour = h
                minute = m
                hasTime = true
            }
        }
        return ParsedDateComponents(year: year, month: month, day: day, hour: hour, minute: minute, hasExplicitTime: hasTime)
    }

    /// Generates locale-proof AppleScript lines that construct a `date` variable without parsing locale strings.
    /// Sets `day` to 1 before setting `year`/`month` so months shorter than 31 days never overflow!
    public static func appleScriptDateLines(varName: String, components c: ParsedDateComponents, atMidnight: Bool = false) -> String {
        let secondsOfDay = atMidnight ? 0 : (c.hour * 3600 + c.minute * 60)
        return """
        set \(varName) to current date
        set day of \(varName) to 1
        set year of \(varName) to \(c.year)
        set month of \(varName) to \(c.month)
        set day of \(varName) to \(c.day)
        set time of \(varName) to \(secondsOfDay)
        """
    }

    private static func normalizedCalendarView(_ raw: String?) -> String? {
        guard let lower = raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        switch lower {
        case "day", "day view": return "day view"
        case "week", "week view": return "week view"
        case "month", "month view": return "month view"
        case "year", "year view": return "year view"
        default: return nil
        }
    }

    // MARK: - Calendar

    private static func executeCalendarViewDate(dateISO: String, view: String?) async -> ActionExecutionResult {
        guard let c = parseISODate(dateISO) else {
            return ActionExecutionResult(succeeded: false, message: "Invalid date format: \(dateISO)")
        }
        let viewClause = normalizedCalendarView(view).map { "\n    switch view to \($0)" } ?? ""
        let script = """
        \(appleScriptDateLines(varName: "targetDate", components: c, atMidnight: true))
        tell application "Calendar"
            activate\(viewClause)
            view calendar at targetDate
        end tell
        """
        let res = await runAppleScript(script, label: "Calendar View Date")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Opened Calendar to \(dateISO).")
    }

    private static func executeCalendarSwitchView(view: String) async -> ActionExecutionResult {
        guard let resolvedView = normalizedCalendarView(view) else {
            return ActionExecutionResult(succeeded: false, message: "Unknown Calendar view: \(view)")
        }
        let script = """
        tell application "Calendar"
            activate
            switch view to \(resolvedView)
        end tell
        """
        let res = await runAppleScript(script, label: "Calendar Switch View")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Switched Calendar to \(resolvedView).")
    }

    private static func executeCalendarCreateEvent(
        title: String,
        startISO: String,
        durationMinutes: Int,
        calendarName: String?,
        notes: String?
    ) async -> ActionExecutionResult {
        guard let c = parseISODate(startISO) else {
            return ActionExecutionResult(succeeded: false, message: "Invalid event date: \(startISO)")
        }
        let safeTitle = escapeAS(title)
        let safeNotes = escapeAS(notes ?? "")
        let durSec = max(15, min(durationMinutes, 720)) * 60
        let calendarLookup: String = {
            if let cal = calendarName?.trimmingCharacters(in: .whitespacesAndNewlines), !cal.isEmpty {
                let escCal = escapeAS(cal)
                return """
                set targetCal to first calendar whose name is "\(escCal)"
                """
            }
            return """
            set targetCal to missing value
            repeat with cal in calendars
                if writable of cal is true then
                    set targetCal to cal
                    exit repeat
                end if
            end repeat
            if targetCal is missing value then set targetCal to first calendar
            """
        }()
        let script = """
        \(appleScriptDateLines(varName: "startDate", components: c, atMidnight: false))
        set endDate to startDate + \(durSec)
        tell application "Calendar"
            activate
            \(calendarLookup)
            tell targetCal
                make new event at end with properties {summary:"\(safeTitle)", start date:startDate, end date:endDate, description:"\(safeNotes)"}
            end tell
            view calendar at startDate
        end tell
        """
        let res = await runAppleScript(script, label: "Calendar Create Event")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Created event \"\(title)\" on \(startISO).")
    }

    private static func executeCalendarUpdateEvent(
        oldTitle: String,
        newTitle: String?,
        dateISO: String?,
        newStartISO: String?
    ) async -> ActionExecutionResult {
        let escOld = escapeAS(oldTitle)
        var dateFilterBlock = ""
        var matchPredicate = "summary contains \"\(escOld)\""
        if let dateISO, let c = parseISODate(dateISO) {
            dateFilterBlock = """
            \(appleScriptDateLines(varName: "dayStart", components: c, atMidnight: true))
            set dayEnd to dayStart + 86400
            """
            matchPredicate = "summary contains \"\(escOld)\" and start date is greater than or equal to dayStart and start date is less than dayEnd"
        }
        var updateStatements: [String] = []
        if let newTitle = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !newTitle.isEmpty {
            updateStatements.append("set summary of targetEv to \"\(escapeAS(newTitle))\"")
        }
        var newStartBlock = ""
        if let newStartISO, let nc = parseISODate(newStartISO) {
            newStartBlock = appleScriptDateLines(varName: "newStartDate", components: nc, atMidnight: false)
            updateStatements.append("""
            set evDur to (end date of targetEv) - (start date of targetEv)
            set start date of targetEv to newStartDate
            set end date of targetEv to newStartDate + evDur
            """)
        }
        guard !updateStatements.isEmpty else {
            return ActionExecutionResult(succeeded: false, message: "No changes specified for event \"\(oldTitle)\".")
        }
        let updates = updateStatements.joined(separator: "\n                    ")
        let script = """
        \(dateFilterBlock)
        \(newStartBlock)
        set updatedFlag to false
        tell application "Calendar"
            activate
            repeat with cal in calendars
                if writable of cal is true then
                    try
                        set matched to (every event of cal whose \(matchPredicate))
                        if (count of matched) > 0 then
                            set targetEv to item 1 of matched
                            \(updates)
                            view calendar at (start date of targetEv)
                            set updatedFlag to true
                            exit repeat
                        end if
                    end try
                end if
            end repeat
        end tell
        if updatedFlag is false then error "Could not find writable event matching \\"\(escOld)\\"."
        """
        let res = await runAppleScript(script, label: "Calendar Update Event", timeoutSeconds: 12)
        guard res.succeeded else { return res }
        let label = newTitle.map { "Renamed \"\(oldTitle)\" to \"\($0)\"." } ?? "Updated event \"\(oldTitle)\"."
        return ActionExecutionResult(succeeded: true, message: label)
    }

    private static func executeCalendarReadEvents(dateISO: String, days: Int) async -> ActionExecutionResult {
        guard let c = parseISODate(dateISO) else {
            return ActionExecutionResult(succeeded: false, message: "Invalid date format: \(dateISO)")
        }
        let spanSeconds = days * 86400
        let script = """
        \(appleScriptDateLines(varName: "startDate", components: c, atMidnight: true))
        set endDate to startDate + \(spanSeconds)
        set outputLines to {}
        tell application "Calendar"
            repeat with cal in calendars
                try
                    set matchedEvents to (every event of cal whose start date is greater than or equal to startDate and start date is less than endDate)
                    repeat with ev in matchedEvents
                        set evTitle to summary of ev
                        set evStart to time string of (start date of ev)
                        set end of outputLines to (evStart & " - " & evTitle)
                    end repeat
                end try
            end repeat
        end tell
        if (count of outputLines) is 0 then
            return "No events scheduled for \(dateISO)."
        else
            set AppleScript's text item delimiters to linefeed
            return outputLines as text
        end if
        """
        let res = await runAppleScript(script, label: "Calendar Read Events", timeoutSeconds: 12)
        guard res.succeeded else { return res }
        let out = res.output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "No events scheduled for \(dateISO)."
        return ActionExecutionResult(succeeded: true, message: "Checked Calendar for \(dateISO).", output: out)
    }

    // MARK: - Notes

    private static func executeNotesCreate(title: String, body: String, folder: String?) async -> ActionExecutionResult {
        let htmlTitle = escapeHTML(title)
        let htmlBody = escapeHTML(body).replacingOccurrences(of: "\n", with: "<br>")
        let fullHTML = escapeAS("<h1>\(htmlTitle)</h1><div>\(htmlBody)</div>")
        let targetSpec: String = {
            if let folder = folder?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty {
                return "folder \"\(escapeAS(folder))\""
            }
            return "default account"
        }()
        let script = """
        tell application "Notes"
            activate
            set newNote to make new note at \(targetSpec) with properties {body:"\(fullHTML)"}
            show newNote
        end tell
        """
        let res = await runAppleScript(script, label: "Notes Create")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Created note \"\(title)\" in Notes.")
    }

    private static func executeNotesOpen(query: String) async -> ActionExecutionResult {
        let escQuery = escapeAS(query)
        let script = """
        tell application "Notes"
            activate
            set matched to (every note whose name contains "\(escQuery)")
            if (count of matched) is 0 then
                set matched to (every note whose body contains "\(escQuery)")
            end if
            if (count of matched) is 0 then error "No note matching \\"\(escQuery)\\" was found."
            show (item 1 of matched)
            return name of (item 1 of matched)
        end tell
        """
        let res = await runAppleScript(script, label: "Notes Open")
        guard res.succeeded else { return res }
        let openedName = res.output ?? query
        return ActionExecutionResult(succeeded: true, message: "Opened note \"\(openedName)\".", output: openedName)
    }

    private static func executeNotesAppend(title: String, text: String) async -> ActionExecutionResult {
        let escTitle = escapeAS(title)
        let escAddition = escapeAS("<div>\(escapeHTML(text).replacingOccurrences(of: "\n", with: "<br>"))</div>")
        let script = """
        tell application "Notes"
            activate
            set matched to (every note whose name contains "\(escTitle)")
            if (count of matched) is 0 then error "No note matching \\"\(escTitle)\\" was found."
            set targetNote to item 1 of matched
            set body of targetNote to (body of targetNote) & "\(escAddition)"
            show targetNote
        end tell
        """
        let res = await runAppleScript(script, label: "Notes Append")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Appended to note \"\(title)\".")
    }

    // MARK: - Reminders

    private static func executeRemindersCreate(
        title: String,
        dueISO: String?,
        listName: String?,
        notes: String?
    ) async -> ActionExecutionResult {
        let escTitle = escapeAS(title)
        let escNotes = escapeAS(notes ?? "")
        let dateBlock: String
        let dueProp: String
        if let dueISO, let c = parseISODate(dueISO) {
            dateBlock = appleScriptDateLines(varName: "dueDate", components: c, atMidnight: !c.hasExplicitTime)
            dueProp = ", due date:dueDate"
        } else {
            dateBlock = ""
            dueProp = ""
        }
        let targetList: String = {
            if let listName = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !listName.isEmpty {
                return "list \"\(escapeAS(listName))\""
            }
            return "default list"
        }()
        let script = """
        \(dateBlock)
        tell application "Reminders"
            tell \(targetList)
                make new reminder with properties {name:"\(escTitle)", body:"\(escNotes)"\(dueProp)}
            end tell
        end tell
        """
        let res = await runAppleScript(script, label: "Reminders Create")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Added reminder \"\(title)\".")
    }

    private static func executeRemindersList(listName: String?) async -> ActionExecutionResult {
        let targetSpec: String = {
            if let listName = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !listName.isEmpty {
                return "(every reminder of list \"\(escapeAS(listName))\" whose completed is false)"
            }
            return "(every reminder whose completed is false)"
        }()
        let script = """
        set outLines to {}
        tell application "Reminders"
            set itemsList to \(targetSpec)
            set maxCount to count of itemsList
            if maxCount > 12 then set maxCount to 12
            repeat with i from 1 to maxCount
                set r to item i of itemsList
                set end of outLines to (name of r)
            end repeat
        end tell
        if (count of outLines) is 0 then
            return "You have no active reminders."
        else
            set AppleScript's text item delimiters to ", "
            return "Active reminders: " & (outLines as text)
        end if
        """
        let res = await runAppleScript(script, label: "Reminders List", timeoutSeconds: 12)
        guard res.succeeded else { return res }
        let out = res.output ?? "You have no active reminders."
        return ActionExecutionResult(succeeded: true, message: "Listed reminders.", output: out)
    }

    // MARK: - Mail

    private static func executeMailCompose(to: [String], subject: String, body: String) async -> ActionExecutionResult {
        let escSubject = escapeAS(subject)
        let escBody = escapeAS(body)
        let recipientLines = to
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "make new to recipient at end of to recipients with properties {address:\"\(escapeAS($0))\"}" }
            .joined(separator: "\n                ")

        let script = """
        tell application "Mail"
            activate
            set draftMsg to make new outgoing message with properties {subject:"\(escSubject)", content:"\(escBody)", visible:true}
            tell draftMsg
                \(recipientLines)
            end tell
        end tell
        """
        let res = await runAppleScript(script, label: "Mail Compose")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Opened Mail draft.")
    }

    private static func executeMailReadRecent(query: String?, onlyUnread: Bool, limit: Int) async -> ActionExecutionResult {
        let filterClause: String
        if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let esc = escapeAS(query)
            if onlyUnread {
                filterClause = "(messages of inbox whose read status is false and (sender contains \"\(esc)\" or subject contains \"\(esc)\"))"
            } else {
                filterClause = "(messages of inbox whose sender contains \"\(esc)\" or subject contains \"\(esc)\")"
            }
        } else if onlyUnread {
            filterClause = "(messages of inbox whose read status is false)"
        } else {
            filterClause = "(messages 1 thru \(limit) of inbox)"
        }

        let script = """
        set outLines to {}
        tell application "Mail"
            set matched to \(filterClause)
            set totalCount to count of matched
            if totalCount > \(limit) then set totalCount to \(limit)
            repeat with i from 1 to totalCount
                set m to item i of matched
                set s to subject of m
                set f to sender of m
                set end of outLines to (f & ": " & s)
            end repeat
        end tell
        if (count of outLines) is 0 then
            return "No matching emails found in Inbox."
        else
            set AppleScript's text item delimiters to linefeed
            return outLines as text
        end if
        """
        let res = await runAppleScript(script, label: "Mail Read Recent", timeoutSeconds: 12)
        guard res.succeeded else { return res }
        let out = res.output ?? "No matching emails found in Inbox."
        return ActionExecutionResult(succeeded: true, message: "Checked Mail.", output: out)
    }

    // MARK: - Messages

    private static func executeMessagesCompose(recipient: String, body: String?) async -> ActionExecutionResult {
        let encodedRecipient = recipient.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? recipient
        let urlString: String
        if let body = body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty,
           let encodedBody = body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            urlString = "sms:\(encodedRecipient)&body=\(encodedBody)"
        } else {
            urlString = "sms:\(encodedRecipient)"
        }
        guard let url = URL(string: urlString) else {
            return ActionExecutionResult(succeeded: false, message: "Invalid Messages recipient: \(recipient)")
        }
        let opened = await MainActor.run { () -> Bool in
            CommandTiming.current?.mark(.dispatch)
            return NSWorkspace.shared.open(url)
        }
        if opened {
            CommandTiming.current?.mark(.effect)
            return ActionExecutionResult(succeeded: true, message: "Opened Messages compose for \(recipient).")
        }
        return ActionExecutionResult(succeeded: false, message: "Could not open Messages for \(recipient).")
    }

    // MARK: - Finder

    private static func executeFinderRevealLatestDownload() async -> ActionExecutionResult {
        let downloadsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: downloadsURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ActionExecutionResult(succeeded: false, message: "Could not read ~/Downloads.")
        }
        let latest = contents.max { a, b in
            let dateA = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let dateB = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return dateA < dateB
        }
        guard let latest else {
            return ActionExecutionResult(succeeded: false, message: "Downloads folder is empty.")
        }
        await MainActor.run {
            CommandTiming.current?.mark(.dispatch)
            NSWorkspace.shared.activateFileViewerSelecting([latest])
            CommandTiming.current?.mark(.effect)
        }
        return ActionExecutionResult(
            succeeded: true,
            message: "Revealed latest download \"\(latest.lastPathComponent)\" in Finder.",
            output: latest.lastPathComponent
        )
    }

    private static func executeFinderNewFolder(name: String, inFolder: String?) async -> ActionExecutionResult {
        let safeName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/\\:")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeName.isEmpty else {
            return ActionExecutionResult(succeeded: false, message: "Folder name was empty.")
        }
        if let inFolder = inFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !inFolder.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let baseURL: URL = switch inFolder.lowercased() {
            case "desktop": home.appendingPathComponent("Desktop", isDirectory: true)
            case "documents": home.appendingPathComponent("Documents", isDirectory: true)
            case "downloads": home.appendingPathComponent("Downloads", isDirectory: true)
            case "home", "~": home
            default: URL(fileURLWithPath: (inFolder as NSString).expandingTildeInPath, isDirectory: true)
            }
            let targetURL = baseURL.appendingPathComponent(safeName, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                await MainActor.run {
                    NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                }
                return ActionExecutionResult(succeeded: true, message: "Created folder \"\(safeName)\" in \(baseURL.lastPathComponent).")
            } catch {
                return ActionExecutionResult(succeeded: false, message: "Could not create folder: \(error.localizedDescription)")
            }
        }
        let escName = escapeAS(safeName)
        let script = """
        tell application "Finder"
            activate
            if (count of Finder windows) > 0 then
                set targetDir to target of front Finder window
            else
                set targetDir to desktop
            end if
            set createdFolder to make new folder at targetDir with properties {name:"\(escName)"}
            select createdFolder
        end tell
        """
        let res = await runAppleScript(script, label: "Finder New Folder")
        guard res.succeeded else { return res }
        return ActionExecutionResult(succeeded: true, message: "Created folder \"\(safeName)\" in Finder.")
    }

    // MARK: - Contacts

    private static func executeContactsFind(query: String) async -> ActionExecutionResult {
        let escQuery = escapeAS(query)
        let script = """
        set outLines to {}
        tell application "Contacts"
            set matched to (every person whose name contains "\(escQuery)")
            set maxCount to count of matched
            if maxCount > 5 then set maxCount to 5
            repeat with i from 1 to maxCount
                set p to item i of matched
                set pName to name of p
                set details to {}
                try
                    repeat with ph in phones of p
                        set end of details to (value of ph)
                    end repeat
                end try
                try
                    repeat with em in emails of p
                        set end of details to (value of em)
                    end repeat
                end try
                set AppleScript's text item delimiters to ", "
                set detailText to details as text
                if detailText is "" then
                    set end of outLines to pName
                else
                    set end of outLines to (pName & ": " & detailText)
                end if
            end repeat
        end tell
        if (count of outLines) is 0 then
            return "No contact found matching \(query)."
        else
            set AppleScript's text item delimiters to linefeed
            return outLines as text
        end if
        """
        let res = await runAppleScript(script, label: "Contacts Find", timeoutSeconds: 10)
        guard res.succeeded else { return res }
        let out = res.output ?? "No contact found matching \(query)."
        return ActionExecutionResult(succeeded: true, message: "Looked up \"\(query)\" in Contacts.", output: out)
    }

    // MARK: - Escaping & Process Runner

    private static func escapeAS(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func runAppleScript(_ script: String, label: String, timeoutSeconds: Double = 10) async -> ActionExecutionResult {
        let trace = CommandTiming.current
        guard !Task.isCancelled else {
            return ActionExecutionResult(succeeded: false, message: "Action cancelled.")
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let lock = NSLock()
                var didResume = false
                func finish(_ result: ActionExecutionResult) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !didResume else { return }
                    didResume = true
                    continuation.resume(returning: result)
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning { process.terminate() }
                    finish(ActionExecutionResult(succeeded: false, message: "\(label) timed out."))
                }

                do {
                    trace?.mark(.dispatch)
                    try process.run()
                    timer.resume()
                    process.waitUntilExit()
                    timer.cancel()

                    let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if process.terminationStatus == 0 {
                        trace?.mark(.effect)
                        finish(ActionExecutionResult(
                            succeeded: true,
                            message: "\(label) succeeded.",
                            output: stdout.isEmpty ? nil : stdout
                        ))
                    } else {
                        let detail = stderr.isEmpty ? "Exit code \(process.terminationStatus)" : stderr
                        finish(ActionExecutionResult(
                            succeeded: false,
                            message: "\(label) failed: \(detail)",
                            output: stdout.isEmpty ? nil : stdout
                        ))
                    }
                } catch {
                    timer.cancel()
                    timer.resume()
                    finish(ActionExecutionResult(succeeded: false, message: "\(label) failed: \(error.localizedDescription)"))
                }
            }
        }
    }
}
