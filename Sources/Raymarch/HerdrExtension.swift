import AppKit
import RaymarchCore

/// The coding agents running in Herdr's terminals (herdr-core, `hc`), listed and messaged as `AgentList`
/// describes.
@MainActor
final class HerdrExtension: AgentSearchProvider {
    static let id = "herdr"
    private let host: ExtensionHost
    private var cliSetting = "", appCLISetting = ""
    private let home = NSHomeDirectory()

    private lazy var list = AgentList<HerdrAgents.Agent>(host: host, source: .init(
        name: "Herdr", id: Self.id,
        missing: "herdr-core (hc) wasn't found; set extensions.herdr.cli", stopped: "herdr-core isn't running",
        // What the agent is doing, from the title it gave its terminal, and where.
        label: { a in
            let space = a.place.components(separatedBy: " / ").first ?? ""
            // The space is in the title only when it says more than the folder on the right.
            let named = space.isEmpty || space == a.cwd.map({ ($0 as NSString).lastPathComponent }) ? nil : space
            return AgentLabel(title: [a.title ?? a.app, named, a.machine].compactMap { $0 }.joined(separator: " · "),
                              dir: a.cwd.map { AgentRows.folder($0) } ?? (space.isEmpty ? a.address : space),
                              app: a.app, status: a.status, place: a.place)
        },
        fetch: { [unowned self] in
            guard let cli else { return nil }
            return { await Self.agents(cli) }
        },
        send: { [unowned self] in send($0, to: $1) },
        show: { [unowned self] in show($0) },
        read: { [unowned self] a in
            guard let cli else { return nil }
            return {
                let r = await Subprocess.run(cli, ["read", a.address])
                return r.ok ? String(decoding: r.data, as: UTF8.self) : nil
            }
        }))

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        cliSetting = try s.path("cli")
        appCLISetting = try s.path("app_cli")
        list.interval = max(0.5, try s.double("refresh"))
        list.inRoot = try s.bool("in_root")
    }

    func panelDidClose() { list.stop() }
    func disable() { list.stop() }
    func searchAgents(_ query: String) -> PanelResults { list.searchAgents(query) }

    func lead(for query: String) -> [PanelItem] { list.lead(for: query) }
    func last(for query: String) -> [PanelItem] { list.last(for: query) }

    private func find(_ setting: String, _ names: [String]) -> String? {
        if !setting.isEmpty { return FileManager.default.isExecutableFile(atPath: setting) ? setting : nil }
        let dirs = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.flatMap { d in names.map { d + "/" + $0 } }.first(where: FileManager.default.isExecutableFile(atPath:))
    }
    /// herdr-core, which runs the terminals.
    private var cli: String? { find(cliSetting, ["hc", "herdr-core"]) }
    /// herdr-app, which drives the window.
    private var appCLI: String? { find(appCLISetting, ["herdr-app"]) }

    /// Pastes the message into the agent's terminal and presses Enter; hc holds it while you have a draft there.
    private func send(_ text: String, to a: HerdrAgents.Agent) {
        guard let cli else { return }
        Task {
            let out = await Self.run(cli, ["send", a.address, text])
            if !out.ok { NSLog("raymarch: hc send to \(a.address) failed: \(String(decoding: out.data, as: UTF8.self))") }
        }
    }

    /// Brings the Herdr window forward on the agent's space, tab and pane.
    private func show(_ a: HerdrAgents.Agent) {
        let appCLI = appCLI
        Task {
            if let appCLI { _ = await Self.run(appCLI, ["do", "agent.focus", "--terminal", a.address]) }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AgentRows.herdrID) {
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    /// The live agents, each with the title it gave its terminal, which `hc ls` leaves out.
    nonisolated private static func agents(_ cli: String) async -> [HerdrAgents.Agent]? {
        let list = await run(cli, ["ls", "--json"])
        guard list.ok else { return nil }
        let agents = HerdrAgents.agents(listing: list.data)
        let titles = await withTaskGroup(of: (Int, String?).self) { group in
            for (i, a) in agents.enumerated() {
                group.addTask {
                    let got = await run(cli, ["get", a.address, "--json"])
                    return (i, got.ok ? HerdrAgents.title(get: got.data, app: a.app) : nil)
                }
            }
            return await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        return agents.enumerated().map { i, a in var a = a; a.title = titles[i]; return a }
    }

    /// Runs a Herdr command; what it writes to stderr is part of the reply, for the log.
    nonisolated private static func run(_ exe: String, _ args: [String]) async -> Subprocess.Reply {
        await Subprocess.run(exe, args, errors: true)
    }
}
