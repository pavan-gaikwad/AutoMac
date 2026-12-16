import AppKit

/// @impl LOW_LATENCY.catalog
public enum ShortcutCatalog {
    struct Name {
        let key: String
        let names: [String]
        var title: String { names[0] }

        init(_ key: String, _ title: String, _ aliases: String...) {
            self.key = key
            names = [title] + aliases
        }

        func matches(_ value: String) -> Bool {
            names.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
    }

    static let apps = [
        Name("net.whatsapp.WhatsApp", "WhatsApp", "Whats App"),
        Name("com.microsoft.VSCode", "Visual Studio Code", "VS Code", "VSCode"),
        Name("com.apple.systempreferences", "System Settings", "System Preferences"),
        Name("com.microsoft.Word", "Microsoft Word", "MS Word"),
        Name("com.microsoft.Excel", "Microsoft Excel", "MS Excel"),
        Name("com.microsoft.Powerpoint", "Microsoft PowerPoint", "PowerPoint", "Power Point"),
        Name("com.apple.FaceTime", "FaceTime", "Face Time"),
        Name("com.apple.TextEdit", "TextEdit", "Text Edit"),
        Name("com.apple.QuickTimePlayerX", "QuickTime Player", "QuickTime", "Quick Time Player")
    ]

    static let folders = ["Home", "Desktop", "Downloads", "Documents", "Applications"]
    static func directory(_ name: String) -> URL? {
        guard folders.contains(name) else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if name == "Home" { return home }
        if name == "Applications" { return URL(fileURLWithPath: "/Applications", isDirectory: true) }
        return home.appendingPathComponent(name, isDirectory: true)
    }

    static let panes = [
        Name("wifi", "Wi-Fi", "WiFi", "Wi Fi", "Wi‑Fi"),
        Name("bluetooth", "Bluetooth"), Name("sound", "Sound", "Audio"),
        Name("displays", "Displays", "Display", "Screen"), Name("battery", "Battery", "Power"),
        Name("appearance", "Appearance"), Name("privacy", "Privacy & Security", "Privacy", "Security", "Privacy and Security"),
        Name("accessibility", "Accessibility permissions", "Accessibility permission"),
        Name("screen_recording", "Screen Recording", "Screen & System Audio Recording", "Screen Recording permissions"),
        Name("keyboard", "Keyboard"), Name("notifications", "Notifications"),
        Name("network", "Network"), Name("general", "General")
    ]

    static let sites = [
        Name("google", "Google"), Name("youtube", "YouTube", "YT", "You Tube"),
        Name("github", "GitHub", "GH", "Git Hub"), Name("reddit", "Reddit"),
        Name("wikipedia", "Wikipedia", "Wiki"), Name("google maps", "Google Maps", "Maps"),
        Name("amazon", "Amazon"), Name("stack overflow", "Stack Overflow", "StackOverflow"),
        Name("linkedin", "LinkedIn", "Linked In"), Name("x", "X", "Twitter")
    ]

    static func homepage(_ site: Name) -> String {
        if site.key == "google maps" { return "https://www.google.com/maps" }
        let search = URL(string: MacShortcut.buildSiteSearchURL(site: site.key, query: ""))!
        return "https://\(search.host!)/"
    }

    public struct Example: Identifiable {
        public let phrase: String
        public let category: String
        public let aliases: [String]
        public let local: Bool
        public var id: String { phrase }

        public func matches(_ query: String) -> Bool {
            query.isEmpty || ([phrase, category] + aliases).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    @MainActor public static func examples() -> [Example] {
        var rows: [Example] = []
        func add(_ phrase: String, _ category: String, _ aliases: [String] = [], local: Bool = true) {
            rows.append(Example(phrase: phrase, category: category, aliases: aliases, local: local))
        }
        add("Set volume to 40 percent", "System")
        add("Switch to the YouTube tab", "Browser tabs", ["Go to tab 2", "Go to the playing tab"])
        add("Pause YouTube in Firefox", "Media", ["Pause it", "Pause the video"])
        add("Resume YouTube in Firefox", "Media", ["Resume it", "Unpause"])
        add("Which app is in front?", "Mac status", ["What apps are open?", "What version of macOS am I running?"])
        add("Open my browser", "Browser")
        add("Visit example.com", "Website")
        add("Search for jazz", "Web search")
        for folder in folders {
            add("Show \(folder) in Finder", "Folder", ["Open my \(folder) folder"])
        }
        for pane in panes { add("Open \(pane.title) settings", "System Settings", pane.names) }
        for site in sites {
            add("Open \(site.title) website", "Website", site.names)
            add("Search \(site.title) for jazz", "Site search", site.names + ["Find jazz on \(site.title)", "Search for jazz on \(site.title)"])
        }
        var names = Set(MacSystemContextCollector.collectInstalledAppsSample())
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let name = app.localizedName { names.insert(name) }
        }
        for name in names.sorted() {
            let phrase = "Open \(name) app"
            guard case .run(.activate(let target), _) = LocalCommand.parse(phrase, resolve: AppTarget.installed, handler: { _ in nil }) else { continue }
            let aliases = apps.first { $0.key == target.bundleID }?.names.dropFirst().map { $0 } ?? []
            add(phrase, "App", aliases + AppTarget.browserAliases.filter { $0.value == name.lowercased() }.keys.sorted())
        }
        for (phrase, category) in [("Reopen the last tab", "Browser tabs"), ("Minimize this window", "Windows"),
                                   ("Pause music", "Media")] {
            add(phrase, category, local: false)
        }
        return rows
    }
}
