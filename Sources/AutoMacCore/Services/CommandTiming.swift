import Foundation

/// @impl LOW_LATENCY.timing
/// A task-local trace follows work across actors. Only fixed labels and numbers enter history.
public final class CommandTiming: @unchecked Sendable, Identifiable {
    @TaskLocal public static var current: CommandTiming?
    public enum Input: String, Sendable { case typed, pushToTalk, toggle }
    public enum Role: String, CaseIterable, Sendable {
        case planner, decision, generation, verification, answer, speech, other
    }
    @TaskLocal static var role: Role = .other
    public enum Stage: String, Sendable, CaseIterable {
        case audio, lastVoice, partial, stable, release, final, commit, dispatch, earlyFocus, effect
        case navigation, results, verified, hud, playback, speechRequest, snapshot, planning, approval
        case discovery, capture, accessibility, ocr, jpeg, decision, zoom, focus, execution, settle, verification, http
        case local, planned, visual, media, system, answer, warm, cold, satisfied, search, app, folder, pane, address, question
        case trial, predicted, matched, corrected, restoreSkipped, restored, eligible
        case completed, failed, cancelled, denied, review, empty
    }
    public struct Span: Sendable {
        public let stage: Stage
        public let start: Int
        public let end: Int
    }
    public struct Report: Sendable {
        public let input: Input
        public fileprivate(set) var marks: [Stage: Int] = [:]
        public fileprivate(set) var spans: [Span] = []
        public fileprivate(set) var requests = 0, bytes = 0, captures = 0, retries = 0, cacheHits = 0

        public fileprivate(set) var requestsByRole: [Role: Int] = [:]

        public var route: String {
            let labels: [Stage] = [.local, .planned, .visual, .media, .system, .answer, .app, .folder, .pane, .search, .address, .question, .warm, .cold, .satisfied]
            return ([input.rawValue] + labels.filter { marks[$0] != nil }.map(\.rawValue)).joined(separator: " · ")
        }
        public var outcome: String {
            let states: [Stage] = [.denied, .cancelled, .failed, .completed, .review, .empty]
            return states.first { marks[$0] != nil }?.rawValue ?? "active"
        }
        public func offset(_ stage: Stage) -> Int? {
            guard let release = marks[.release], let event = marks[stage] else { return nil }
            return event - release
        }
        public var summary: String {
            let effect = offset(.effect).map { "\($0) ms" } ?? "—"
            let end = offset(.hud).map { "\($0) ms" } ?? "—"
            return "\(route) · \(outcome)\nEffect \(effect) · HUD \(end) · \(requests) requests · \(captures) captures"
        }
        public var details: String {
            let roles = Role.allCases.compactMap { role in requestsByRole[role].map { "\(role.rawValue) \($0)" } }
            let events = marks.map { ($1, "\($1) ms  \($0.rawValue)") }
            let intervals = spans.map { ($0.start, "\($0.start)–\($0.end) ms  \($0.stage.rawValue)  (\($0.end - $0.start) ms)") }
            return "\(bytes) bytes · \(retries) retries · \(cacheHits) cache hits\n" +
                (roles.isEmpty ? "" : roles.joined(separator: " · ") + "\n") +
                (events + intervals).sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "\n")
        }
        public static func predictions(_ reports: [Report]) -> String {
            let voice = reports.filter { $0.input != .typed && $0.outcome != "active" }
            let predictions = voice.filter { $0.marks[.predicted] != nil }
            let hits = predictions.filter { $0.marks[.matched] != nil }.count
            let eligible = predictions.filter {
                guard let start = $0.marks[.eligible], let release = $0.marks[.release],
                      $0.marks[.trial] != nil else { return false }
                return release - start >= 600
            }
            let early = eligible.filter { ($0.offset(.effect) ?? 0) < 0 && $0.marks[.matched] != nil }.count
            return "Voice · \(predictions.count)/\(voice.count) predicted · \(hits) matched · \(early)/\(eligible.count) early (≥600 ms lead)"
        }
        public func cohort(_ reports: [Report]) -> String {
            let cohort = reports.filter { $0.route == route && $0.outcome != "active" }
            func stats(_ stage: Stage) -> String {
                let values = cohort.filter { $0.outcome == "completed" }.compactMap { $0.offset(stage) }.sorted()
                guard !values.isEmpty else { return "—" }
                let mid = (values[(values.count-1)/2] + values[values.count/2]) / 2
                return "\(mid)/\(values[(values.count * 95 - 1)/100]) ms (n=\(values.count))"
            }
            return "Median/p95 · \(cohort.count) runs · \(cohort.filter { $0.outcome == "failed" }.count) failed\nEffect \(stats(.effect)) · HUD \(stats(.hud))"
        }
    }

    public let id = UUID()
    private let lock = NSLock()
    private let origin = DispatchTime.now().uptimeNanoseconds
    private var data: Report
    public init(_ input: Input) { data = Report(input: input) }
    public var now: Int { Int((DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000) }
    public var report: Report { lock.withLock { data } }
    public func mark(_ stage: Stage, at time: Int? = nil) {
        lock.withLock {
            if stage == .lastVoice || data.marks[stage] == nil { data.marks[stage] = time ?? now }
        }
    }
    @discardableResult
    func begin(_ stage: Stage) -> @Sendable () -> Void {
        let start = now
        return { [self] in
            lock.withLock {
                if data.spans.count < 400 { data.spans.append(Span(stage: stage, start: start, end: now)) }
            }
        }
    }
    func request(bytes: Int, retry: Bool) {
        lock.withLock {
            data.requests += 1
            data.requestsByRole[Self.role, default: 0] += 1
            data.bytes += bytes
            if retry { data.retries += 1 }
        }
    }
    func received(_ bytes: Int) { lock.withLock { data.bytes += bytes } }
    func captured() { lock.withLock { data.captures += 1 } }
    func cached() { lock.withLock { data.cacheHits += 1 } }
}
