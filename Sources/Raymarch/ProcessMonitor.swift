import AppKit
import RaymarchCore

/// The process and port lists in the macos: command group.
@MainActor
final class ProcessMonitor {
    enum List: String {
        case procs, ports

        var command: String { "macos:\(rawValue)" }
        var placeholder: String { self == .procs ? "search by name or PID" : "search by port or process" }
        var emptyMessage: String { self == .procs ? "No matching processes" : "No matching ports" }
        var symbol: String { self == .procs ? "waveform.path.ecg" : "network" }
    }

    private enum Signal: Int32 {
        case terminate = 15, kill = 9

        var title: String { self == .terminate ? "Terminate" : "Force Kill" }
        var name: String { self == .terminate ? "SIGTERM" : "SIGKILL" }
    }

    private struct Snapshot: Sendable {
        let processes: [ProcessLists.RunningProcess]
        var ports: [ProcessLists.ListeningPort] = []
    }

    private enum SignalResult: Sendable {
        case sent, needsAdmin, gone, failed(String)
    }

    private final class Listing {
        let list: List
        var snapshot: Result<Snapshot, Error>?
        var watch: Task<Void, Never>?

        init(_ list: List) { self.list = list }
    }

    private final class Confirmation {
        enum Step {
            case confirm, administrator, working, failed(String)
        }

        var step = Step.confirm
        var active = true
    }

    private let host: ExtensionHost
    private let interval: () -> Double

    init(host: ExtensionHost, interval: @escaping () -> Double) {
        self.host = host
        self.interval = interval
    }

    func open(_ list: List) {
        host.present(mode(Listing(list)), "")
    }

    private func mode(_ listing: Listing) -> PanelMode {
        let list = listing.list
        var mode = PanelMode(name: list.command, placeholder: list.placeholder) { [unowned self] query in
            if listing.watch == nil { watch(listing) }
            switch listing.snapshot {
            case nil:
                return PanelResults([PanelItem(title: "Loading…", iconPath: nil, keepsOpen: true, busy: true) {}])
            case .failure:
                return PanelResults([message(list == .procs ? "Could not list processes" : "Could not list ports")])
            case .success(let snapshot):
                return rows(snapshot, listing: listing, query: query)
            }
        } onClose: { [unowned self] in
            host.root("")
        }
        mode.onLeave = {
            listing.watch?.cancel()
            listing.watch = nil
        }
        return mode
    }

    private func watch(_ listing: Listing) {
        let list = listing.list
        listing.watch = Task { [weak self, weak listing] in
            while !Task.isCancelled {
                let snapshot = await Task.detached(priority: .userInitiated) {
                    Result { try Self.scan(list) }
                }.value
                guard !Task.isCancelled, let delay = self?.publish(snapshot, to: listing) else { return }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func publish(_ snapshot: Result<Snapshot, Error>, to listing: Listing?) -> Double? {
        guard let listing else { return nil }
        listing.snapshot = snapshot
        host.refresh(listing.list.command)
        return interval()
    }

    private func rows(_ snapshot: Snapshot, listing: Listing, query: String) -> PanelResults {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let list = listing.list
        let symbol = host.symbol(list.command, list.symbol)
        switch list {
        case .procs:
            let shown = snapshot.processes.filter { $0.matches(typed) }
            guard !shown.isEmpty else { break }
            let ids = shown.map { "\($0.pid) \($0.identity)" }
            return PanelResults(count: shown.count, selectionIDs: ids) { [unowned self] i in
                let process = shown[i]
                let cpu = String(format: "%.1f%%", process.cpu)
                let bytes = process.residentKiB.multipliedReportingOverflow(by: 1024)
                let memory = ByteCountFormatter.string(fromByteCount: bytes.overflow ? Int64.max : bytes.partialValue,
                                                       countStyle: .memory)
                return row(process.name, "\(cpu) · \(memory) · PID \(process.pid)", symbol: symbol,
                           target: process, listing: listing, query: query)
            }
        case .ports:
            let shown = snapshot.ports.filter { $0.matches(typed) }
            guard !shown.isEmpty else { break }
            let processes = Swift.Dictionary(snapshot.processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
            let ids = shown.map { "\($0.transport.rawValue) \($0.port) \($0.pid) \(processes[$0.pid]?.identity ?? $0.name)" }
            return PanelResults(count: shown.count, selectionIDs: ids) { [unowned self] i in
                let port = shown[i]
                let process = processes[port.pid]
                let title = "\(port.transport.rawValue) \(port.port) · \(port.name)"
                return row(title, "PID \(port.pid)", symbol: symbol, target: process, listing: listing, query: query)
            }
        }
        return PanelResults([message(list.emptyMessage)])
    }

    private func row(_ title: String, _ label: String, symbol: String, target: ProcessLists.RunningProcess?,
                     listing: Listing, query: String) -> PanelItem {
        var item = PanelItem(title: title, iconPath: nil, symbol: symbol,
                             kind: ItemKind(label: label, standalone: true), keepsOpen: true,
                             launchTitle: "Terminate") { [unowned self] in
            confirm(target, signal: .terminate, listing: listing, query: query)
        }
        item.forceKill = { [unowned self] in confirm(target, signal: .kill, listing: listing, query: query) }
        return item
    }

    private func confirm(_ target: ProcessLists.RunningProcess?, signal: Signal, listing: Listing, query: String) {
        let state = Confirmation()
        let name = "\(listing.list.command)-confirm"
        func back() { host.show(mode(listing), query) }
        var confirmationMode = PanelMode(name: name, placeholder: "confirm process action") { [unowned self] _ in
            guard let target else {
                return PanelResults([message("Could not verify the process. The list will refresh.", action: back)])
            }
            let label = "PID \(target.pid) · \(signal.name)"
            let title = "\(signal.title) \(target.name)?"
            let button: PanelItem
            switch state.step {
            case .confirm:
                button = PanelItem(title: title, iconPath: nil, symbol: "exclamationmark.circle",
                                   kind: ItemKind(label: label, standalone: true), keepsOpen: true,
                                   launchTitle: signal.title) {
                    send(admin: false)
                }
            case .administrator:
                button = PanelItem(title: "Retry as administrator?", iconPath: nil, symbol: "lock",
                                   kind: ItemKind(label: label, standalone: true), keepsOpen: true,
                                   launchTitle: "Retry as Administrator") {
                    send(admin: true)
                }
            case .working:
                button = PanelItem(title: "Sending \(signal.name)…", iconPath: nil, keepsOpen: true, busy: true) {}
            case .failed(let error):
                button = message(error, action: back)
            }
            return PanelResults([button])

            @MainActor func send(admin: Bool) {
                state.step = .working
                host.refresh(name)
                let token = admin ? PermissionSession.shared.begin() : nil
                Task {
                    let result = await Task.detached(priority: .userInitiated) {
                        Self.send(signal, to: target, admin: admin)
                    }.value
                    PermissionSession.shared.finish(token)
                    guard state.active else { return }
                    switch result {
                    case .sent:
                        listing.snapshot = nil
                        back()
                        return
                    case .needsAdmin:
                        state.step = .administrator
                    case .gone:
                        state.step = .failed("The process has exited or changed")
                    case .failed(let error):
                        state.step = .failed(error)
                    }
                    host.refresh(name)
                }
            }
        } onClose: {
            back()
        }
        confirmationMode.onLeave = { state.active = false }
        confirmationMode.allowsLaunchRepeat = false
        host.show(confirmationMode, "")
    }

    private func message(_ title: String, action: @escaping () -> Void = {}) -> PanelItem {
        PanelItem(title: title, iconPath: nil, symbol: "info.circle", keepsOpen: true, action: action)
    }

    // MARK: System calls (off the main thread)

    private nonisolated static func scan(_ list: List) throws -> Snapshot {
        // Read process identities first. A socket found later can then never pick up an identity
        // from a process that reused its PID after the lsof scan.
        let result = try run("/bin/ps", ["-axww", "-o", "pid=,pcpu=,rss=,lstart=,comm="])
        guard result.status == 0 else { throw CocoaError(.fileReadUnknown) }
        var ports: [ProcessLists.ListeningPort] = []
        if list == .ports {
            // TCP and UDP are ORed by lsof. The LISTEN state applies to TCP only.
            let result = try run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-iUDP", "-F0pcPn"])
            ports = ProcessLists.listeningPorts(result.output)
            // lsof exits 1 if no files match its selectors.
            guard result.status == 0 || (result.status == 1 && (result.output.isEmpty || !ports.isEmpty)) else {
                NSLog("raymarch: lsof: \(result.output)")
                throw CocoaError(.fileReadUnknown)
            }
        }
        return Snapshot(processes: ProcessLists.processes(result.output), ports: ports)
    }

    private nonisolated static func send(_ signal: Signal, to target: ProcessLists.RunningProcess, admin: Bool) -> SignalResult {
        let pid = String(target.pid)
        do {
            let current = try run("/bin/ps", ["-ww", "-p", pid, "-o", "lstart=,comm="])
            guard current.status == 0, current.output.trimmingCharacters(in: .whitespacesAndNewlines) == target.identity else {
                return .gone
            }
            if admin {
                // Recheck inside the elevated shell, after macOS has asked for authorization.
                let script = """
                on run argv
                    set pidArg to quoted form of (item 1 of argv)
                    set expected to quoted form of (item 3 of argv)
                    set checkProcess to "current=$(LC_ALL=C TZ=UTC /bin/ps -ww -p " & pidArg & " -o lstart=,comm=) && [ \\"$current\\" = " & expected & " ]"
                    do shell script checkProcess & " && /bin/kill -" & (item 2 of argv) & " " & pidArg with administrator privileges
                end run
                """
                let result = try run("/usr/bin/osascript", ["-e", script, pid, String(signal.rawValue), target.identity])
                if result.status == 0 { return .sent }
                if result.output.contains("(-128)") { return .failed("Administrator authorization canceled") }
                NSLog("raymarch: signal \(signal.name) to PID \(pid): \(result.output)")
                return .failed("Could not send \(signal.name) as administrator")
            }
            if Darwin.kill(target.pid, signal.rawValue) == 0 { return .sent }
            let code = errno
            switch code {
            case EPERM: return .needsAdmin
            case ESRCH: return .gone
            default: return .failed("Could not send \(signal.name): \(String(cString: strerror(code)))")
            }
        } catch {
            return .failed("Could not send \(signal.name): \(error.localizedDescription)")
        }
    }

    private nonisolated static func run(_ path: String, _ arguments: [String]) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment["TZ"] = "UTC"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), process.terminationStatus)
    }
}
