import AppKit
import RaymarchCore
import UserNotifications

/// Follows the agents ai:self_modify started, while Raymarch runs and across its restarts: every
/// few seconds it reads their state from Rex, and when one finishes, posts a notification
/// (self_modify_notify) whose click brings Rex forward on the agent's pane (self_modify_notify_opens_agent),
/// or else opens the launcher, where the finished agent leads the root search until you open it. Needs the rex extension, which gives it the way to read agents.
@MainActor
final class SelfModifyWatch: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SelfModifyWatch()
    private static let key = "selfModifyRuns"

    private(set) var runs = UserDefaults.standard.data(forKey: SelfModifyWatch.key)
        .flatMap { try? JSONDecoder().decode(SelfModifyRuns.self, from: $0) } ?? SelfModifyRuns()
    var notify = true
    var opensAgent = true
    /// The work of reading the agents in the given panes (nil: every agent); set by the rex extension
    /// while it is on.
    var fetch: (() -> (@Sendable (Set<String>?) async -> [RexAgents.Agent]?)?)? { didSet { watch() } }
    /// Opens the launcher, for a click on the notification.
    var show: () -> Void = {}
    /// Brings Rex forward on an agent's pane; set by the rex extension.
    var showAgent: ((RexAgents.Agent) -> Void)?
    private var polling = false

    /// Notifications need a bundle; `swift run` has none.
    private let canNotify = Bundle.main.bundlePath.hasSuffix(".app") && Bundle.main.bundleIdentifier != nil

    override private init() {
        super.init()
        if canNotify { UNUserNotificationCenter.current().delegate = self }
    }

    /// An agent asked for and not yet at work in Rex: `agent` is how it reads until Rex reports it, so
    /// its row shows at once, at work on its task. Its terminal is a stand-in until Rex made one.
    struct Pending {
        let id: Int, task: String, home: Bool, since: Date
        var agent: RexAgents.Agent
    }
    private(set) var pending: [Pending] = []
    private var nextPending = 0
    /// `pending` changed; set by the rex extension, which shows them.
    var pendingChanged: () -> Void = {}

    /// `app` is the agent's program and `dir` where it runs.
    func starting(_ task: String, app: String, dir: String, home: Bool) -> Int {
        nextPending += 1
        pending.append(Pending(id: nextPending, task: task, home: home, since: Date(),
                               agent: RexAgents.starting(app: app, task: task, cwd: dir, in: nil, id: nextPending)))
        pendingChanged()
        return nextPending
    }

    /// Rex made the agent's terminal, or failed to (nil).
    func started(_ id: Int, terminal: RexAgents.Terminal?) {
        if let terminal, let i = pending.firstIndex(where: { $0.id == id }) {
            let p = pending[i]
            pending[i].agent = RexAgents.starting(app: p.agent.app, task: p.task, cwd: p.agent.cwd ?? "", in: terminal, id: id)
        } else {
            pending.removeAll { $0.id == id }
        }
        pendingChanged()
    }

    /// The agent asked for in this pane and not yet at work.
    func pending(pane: String) -> Pending? { pending.first { $0.agent.terminal.blockID == pane } }

    /// Its pane was closed.
    func dropPending(pane: String) {
        pending.removeAll { $0.agent.terminal.blockID == pane }
        pendingChanged()
    }

    /// Drops the ones Rex reports on its own now, by pane: at work, finished, or gone quiet for a
    /// minute. `states` are the agents' states by pane, as last read.
    func prunePending(_ states: [String: String]) {
        pending.removeAll { p in
            if Date().timeIntervalSince(p.since) > 60 { return true }
            let pane = p.agent.terminal.blockID
            if runs.run(pane)?.finished == true { return true }
            return ["working", "running", "blocked"].contains(states[pane] ?? "")
        }
    }

    func add(pane: String, task: String, kind: String? = nil) {
        runs.add(pane: pane, task: task, kind: kind)
        save()
        if notify && canNotify {
            let token = PermissionSession.shared.begin()
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                Task { @MainActor in PermissionSession.shared.dialogFinished(token, granted ? nil : "Notifications are off") }
                if let error { NSLog("raymarch: notifications: \(error)") }
            }
        }
        watch()
    }

    /// You opened the agent: a finished one is done with.
    func opened(_ pane: String) {
        guard runs.run(pane)?.finished == true else { return }
        runs.remove(pane)
        save()
    }

    /// Forgets every agent started; returns their panes, to be closed.
    func closeAll() -> [String] {
        let panes = runs.closeAll()
        save()
        if canNotify { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: panes.map { "self-modify-" + $0 }) }
        return panes
    }

    private func save() {
        if let data = try? JSONEncoder().encode(runs) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    private func watch() {
        guard !polling, !runs.watching.isEmpty, fetch != nil else { return }
        polling = true
        Task {
            while true {
                let panes = runs.watching
                guard !panes.isEmpty, let work = fetch?() else { polling = false; return }
                if let agents = await work(panes) {
                    var found: [String: RexAgents.Agent] = [:]
                    for a in agents where panes.contains(a.terminal.blockID) { found[a.terminal.blockID] = a }
                    let before = runs
                    let done = runs.update(found.mapValues(\.state))
                    if runs != before { save() }
                    for r in done { post(r, found[r.pane]) }
                    // The rows show the finished agents at once, with no new fetch.
                    if !done.isEmpty { pendingChanged() }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Says how the agent ended and what it last reported, from what it told Rex.
    private func post(_ run: SelfModifyRuns.Run, _ agent: RexAgents.Agent?) {
        let n = SelfModifyRuns.notice(run, state: agent?.state ?? "done", message: agent?.message, doing: agent?.title,
                                       session: agent?.terminal.sessionLabel)
        NSLog("raymarch: self_modify: \(n.title): \(run.task): \(n.body)")
        guard notify, canNotify else { return }
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.subtitle = n.subtitle
        content.body = n.body
        content.sound = .default
        content.threadIdentifier = "self-modify"
        content.userInfo = ["pane": run.pane]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "self-modify-" + run.pane,
                                                                     content: content, trigger: nil)) { error in
            if let error { NSLog("raymarch: notification: \(error)") }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let pane = response.notification.request.content.userInfo["pane"] as? String
        Task { @MainActor in await SelfModifyWatch.shared.clicked(pane) }
        done()
    }

    /// Shows the agent the notification was about, or the launcher when it can't be found.
    private func clicked(_ pane: String?) async {
        if opensAgent, let pane, let showAgent, let work = fetch?(),
           let agent = await work([pane])?.first(where: { $0.terminal.blockID == pane }) {
            showAgent(agent)
            opened(pane)
        } else {
            show()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
