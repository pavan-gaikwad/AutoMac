import AppKit

/// @impl LOW_LATENCY.routing
enum CommandRouting {
    enum Route: Equatable {
        case state(Question)
        case screenAnswer
        case visual
        case fastOS
    }

    enum Question: Equatable {
        case foreground, applications, version

        @MainActor func answer() -> String? {
            let workspace = NSWorkspace.shared
            switch self {
            case .foreground:
                let current = workspace.frontmostApplication
                let app = current?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                    ? TargetAppTracker.shared.lastTargetPID.flatMap { NSRunningApplication(processIdentifier: $0) }
                    : current
                guard let app, !app.isTerminated, let name = app.localizedName else { return nil }
                return "\(name) is in front."
            case .applications:
                let names = Set(workspace.runningApplications.compactMap { app in
                    app.activationPolicy == .regular && !app.isTerminated ? app.localizedName : nil
                }).sorted()
                return names.isEmpty ? "No regular apps are open." : "Open apps include \(ListFormatter.localizedString(byJoining: names))."
            case .version:
                let os = ProcessInfo.processInfo.operatingSystemVersion
                return "You’re running macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)."
            }
        }
    }

    static func route(_ goal: String) -> Route {
        let text = goal.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".?!"))
        func matches(_ pattern: String) -> Bool { LocalCommand.groups(pattern, text) != nil }

        if matches(#"^(?:which|what) (?:app|application) (?:is|am i) (?:currently )?(?:in front|active|focused|in|using)$"#)
            || matches(#"^(?:what's|what is) (?:the )?(?:current |active |frontmost )app$"#) {
            return .state(.foreground)
        }
        if matches(#"^(?:(?:what|which) (?:apps|applications) are (?:currently )?(?:open|running)|(?:please )?list (?:my |the )?(?:open|running) (?:apps|applications))$"#) {
            return .state(.applications)
        }
        if matches(#"^(?:what (?:version of macos|macos version) (?:am i running|do i have|is installed)|what(?: is|'s) my macos version)$"#) {
            return .state(.version)
        }
        if matches(#"^(?:(?:please |can you )?(?:read|summari[sz]e|describe|explain) (?:this|my|the|the current|this current) (?:page|screen|document|window|tab)|what(?: is|'s) on (?:my|the|this) screen(?: right now)?)$"#) {
            return .screenAnswer
        }
        // Clearly visual on-screen UI commands & Mac pointer gestures skip the text-only Fast OS round-trip and go straight to Vision Decision Model.
        if matches(#"^(?:(?:hey )?(?:can|could|would) you )?(?:please )?(?:click|tap|select|double[ -]click|double[ -]tap|triple[ -]click|right[ -]click|secondary[ -]click|middle[ -]click|command[ -]click|cmd[ -]click|option[ -]click|alt[ -]click|shift[ -]click|control[ -]click|ctrl[ -]click|open context menu|context menu|scroll|swipe|dismiss|press|type|rename|replace|edit|reply|filter|sort|drag|drop|hover|move (?:the )?(?:cursor|mouse)|point (?:at|to)|scrub|seek|pinch|zoom)\b"#) {
            return .visual
        }
        // Single-step video fullscreen / new-tab link clicks also start visually without needing Fast OS first.
        if !DoneSignalBuilder.isCompoundGoal(goal) && (
            matches(#"\b(?:full[ -]?screen|expand|maximize)\b.*\b(?:video|player|movie|clip|stream|youtube)\b"#)
                || matches(#"\b(?:video|player|movie|clip|stream|youtube)\b.*\b(?:full[ -]?screen|expand|maximize)\b"#)
                || matches(#"^(?:(?:hey )?(?:can|could|would) you )?(?:please )?(?:make|put) (?:this |the |it )?(?:in |into )?full[ -]?screen$"#)
                || matches(#"^(?:(?:hey )?(?:can|could|would) you )?(?:please )?(?:exit|leave) full[ -]?screen$"#)
                || matches(#"\b(?:in a new tab|in new tab|background tab)\b"#)
        ) {
            return .visual
        }
        return .fastOS
    }

    /// Only split an explicitly supported continuation. Never discard an unknown clause.
    @MainActor static func local(
        _ goal: String,
        activeContext: ActiveScreenContext? = nil
    ) -> (command: LocalCommand, summarize: Bool) {
        if let prefix = LocalCommand.groups(#"^(.+?)\s*,?\s+(?:and |then )(?:then )?summari[sz]e (?:it|the (?:page|document|result))[.!]?$"#, goal)?.first,
           case .run(let action, let followUp?) = LocalCommand.parse(prefix, resolve: AppTarget.installed, handler: AppTarget.handler, activeContext: activeContext),
           case .navigate(_, _, true) = action {
            return (.run(action, followUpVisualGoal: followUp), true)
        }
        return (LocalCommand.parse(goal, resolve: AppTarget.installed, handler: AppTarget.handler, activeContext: activeContext), false)
    }
}
