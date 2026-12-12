import AppKit
import CoreLocation
import CoreWLAN
import RaymarchCore

/// Wi-Fi through CoreWLAN. wifi:join lists the networks in range; Enter joins an open or saved one at
/// once, and another opens a view that takes its password. The typed password goes to CoreWLAN in this
/// process, never to a command line. macOS gives network names only to apps allowed Location Services.
/// On a saved network the copy keybind copies the password macOS keeps, after macOS asks to allow it.
@MainActor
final class WiFiExtension: NSObject, LauncherExtension, CLLocationManagerDelegate {
    static let id = "wifi"
    private static let listName = "wifi-join", passwordName = "wifi-password"
    private let host: ExtensionHost
    private var placeholder = ""
    private var refresh = 10.0
    private var clearAfter = 30.0

    private enum State {
        case scanning
        case off
        /// Networks are in range and none has a name: Location Services is not allowed.
        case unnamed
        case loaded([WiFi.Network])
        case failed(String)
    }
    private var state = State.scanning
    private var watching: Task<Void, Never>?
    /// The network a join is in progress for.
    private var joining: String?
    /// The last network joined here, shown as connected when macOS withholds the current name.
    private var joined: String?
    /// Why the last join of a network failed, by name.
    private var problems: [String: String] = [:]
    private lazy var location: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        return m
    }()

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        refresh = try s.double("refresh")
        clearAfter = try s.double("clear_after")
        placeholder = try s.string("placeholder")
    }

    var commands: [Command] {
        [Command(id: "join", title: "join", keepsOpen: true) { [unowned self] in open() }]
    }

    func panelDidClose() { stopWatching() }
    func disable() { stopWatching() }

    private func open() {
        problems = [:]
        if case .loaded = state {} else { state = .scanning }
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        host.present(listMode, "")
        watch()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in if watching != nil { watch() } }
    }

    // MARK: Scanning

    private struct Scan: Sendable {
        var power = true
        var seen: [WiFi.Network] = []
        /// Access points found, with or without a name.
        var found = 0
        var known: Set<String> = []
        var current: String?
        var error: String?
    }

    /// Scans now and again every `refresh` seconds, until the list closes.
    private func watch() {
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if joining == nil { show(await Task.detached(priority: .userInitiated) { Self.scan() }.value) }
                guard refresh > 0 else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(2, refresh) * 1_000_000_000))
            }
        }
    }

    private func stopWatching() {
        watching?.cancel()
        watching = nil
    }

    private func show(_ scan: Scan) {
        guard !Task.isCancelled else { return }
        if let error = scan.error {
            // A failed scan after a good one keeps the list.
            if case .loaded = state {} else { state = .failed(error) }
        } else if !scan.power {
            state = .off
        } else {
            let list = WiFi.list(scan.seen, known: scan.known, current: scan.current ?? joined)
            state = list.isEmpty && scan.found > 0 && location.authorizationStatus != .authorizedAlways ? .unnamed : .loaded(list)
        }
        host.refresh(Self.listName)
    }

    /// Takes a few seconds, so it runs off the main thread.
    private nonisolated static func scan() -> Scan {
        guard let iface = CWWiFiClient.shared().interface() else { return Scan(error: "This Mac has no Wi-Fi") }
        guard iface.powerOn() else { return Scan(power: false) }
        do {
            let found = try iface.scanForNetworks(withSSID: nil)
            var scan = Scan(found: found.count, current: iface.ssid())
            scan.seen = found.compactMap { n in
                guard let ssid = n.ssid, !ssid.isEmpty else { return nil }
                return WiFi.Network(ssid: ssid, rssi: n.rssiValue, secure: !n.supportsSecurity(.none) || n.supportsSecurity(.OWE),
                                    enterprise: enterprise(n))
            }
            let profiles = iface.configuration()?.networkProfiles.array as? [CWNetworkProfile] ?? []
            scan.known = Set(profiles.compactMap(\.ssid))
            return scan
        } catch {
            return Scan(error: "The scan failed: \(error.localizedDescription)")
        }
    }

    private nonisolated static func enterprise(_ n: CWNetwork) -> Bool {
        [CWSecurity.wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise, .dynamicWEP, .enterprise]
            .contains { n.supportsSecurity($0) }
    }

    // MARK: The list

    private var listMode: PanelMode {
        PanelMode(name: Self.listName, placeholder: placeholder) { [unowned self] q in
            switch state {
            case .scanning:
                return PanelResults([PanelItem(title: "Scanning…", iconPath: nil, keepsOpen: true, busy: true) {}])
            case .off:
                return PanelResults([PanelItem(title: "Wi-Fi is off", iconPath: nil, symbol: "wifi.slash",
                                               kind: ItemKind(label: "Turn On", standalone: true), keepsOpen: true) { [unowned self] in turnOn() }])
            case .unnamed:
                return PanelResults([PanelItem(title: "Allow Location Services for Spotter to see network names", iconPath: nil,
                                               symbol: "location.slash", kind: ItemKind(label: "Open Settings", standalone: true),
                                               restoresFocus: false) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                }])
            case .failed(let message):
                return PanelResults([PanelItem(title: message, iconPath: nil, symbol: "xmark.octagon",
                                               kind: ItemKind(label: "Retry", standalone: true), keepsOpen: true) { [unowned self] in
                    state = .scanning
                    host.refresh(Self.listName)
                    watch()
                }])
            case .loaded(let list):
                if list.isEmpty {
                    return PanelResults([PanelItem(title: "No networks in range", iconPath: nil, symbol: "wifi.slash", keepsOpen: true) {}])
                }
                let shown = q.trimmingCharacters(in: .whitespaces).isEmpty ? list : Fuzzy.rank(q, list, limit: .max, name: \.ssid)
                return PanelResults(count: shown.count) { [unowned self] i in row(shown[i]) }
            }
        } onClose: { [unowned self] in
            stopWatching()
            host.root("")
        }
    }

    private func row(_ n: WiFi.Network) -> PanelItem {
        var item = plainRow(n)
        // The copy keybind (⌘C) copies the password macOS saved for the network.
        if n.known && n.secure && !n.enterprise && joining != n.ssid {
            item.copy = ("Copy Password", { [unowned self] in copyPassword(n) })
        }
        return item
    }

    private func plainRow(_ n: WiFi.Network) -> PanelItem {
        if joining == n.ssid {
            return PanelItem(title: "Joining \(n.ssid)", iconPath: nil, kind: ItemKind(label: "Joining", standalone: true),
                             keepsOpen: true, busy: true) {}
        }
        if let problem = problems[n.ssid] {
            return PanelItem(title: n.ssid, iconPath: nil, symbol: "xmark.octagon", kind: ItemKind(label: problem, standalone: true),
                             keepsOpen: true) { [unowned self] in choose(n) }
        }
        if n.current {
            return PanelItem(title: n.ssid, iconPath: nil, symbol: "checkmark.circle", kind: ItemKind(label: n.label, standalone: true),
                             keepsOpen: true) {}
        }
        let symbol = n.secure && !n.known ? "lock" : host.symbol(Self.qualified("join"), "wifi")
        return PanelItem(title: n.ssid, iconPath: nil, symbol: symbol, kind: ItemKind(label: n.label, standalone: true),
                         keepsOpen: true) { [unowned self] in choose(n) }
    }

    private func choose(_ n: WiFi.Network) {
        guard joining == nil else { return }
        problems[n.ssid] = nil
        if n.known || !n.secure { join(n, password: nil) }
        else if n.enterprise { openSettings() }
        else { host.show(passwordMode(n), "") }
    }

    /// Copies the saved password of a network. macOS asks for an administrator first; the panel is
    /// closed by then. A failure opens the list again with the cause on the row.
    private func copyPassword(_ n: WiFi.Network) {
        Task {
            let ssid = n.ssid
            let (password, status) = await Task.detached(priority: .userInitiated) { Self.savedPassword(ssid) }.value
            if let password {
                SecretClipboard.copy(password, clearAfter: clearAfter)
            } else if status != errSecUserCanceled && status != errSecAuthFailed {
                NSLog("raymarch: wifi: password of \(ssid): \(status)")
                problems[ssid] = "No saved password on this Mac"
                host.show(listMode, "")
                watch()
            }
        }
    }

    /// The password the keychain has for a network, or the status of the last keychain that failed.
    private nonisolated static func savedPassword(_ ssid: String) -> (String?, OSStatus) {
        var status = errSecItemNotFound
        for domain in [CWKeychainDomain.system, .user] {
            var password: NSString?
            status = CWKeychainFindWiFiPassword(domain, Data(ssid.utf8), &password)
            if status == errSecSuccess, let password, password.length > 0 { return (password as String, status) }
            if status == errSecUserCanceled { break }
        }
        return (nil, status)
    }

    private func turnOn() {
        do { try CWWiFiClient.shared().interface()?.setPower(true) } catch {
            state = .failed("Couldn't turn Wi-Fi on: \(error.localizedDescription)")
            host.refresh(Self.listName)
            return
        }
        state = .scanning
        host.refresh(Self.listName)
        watch()
    }

    private func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")!)
    }

    // MARK: The password

    /// Takes the password of a network: Enter on the typed text joins it.
    private func passwordMode(_ n: WiFi.Network) -> PanelMode {
        PanelMode(name: Self.passwordName, placeholder: "password for \(n.ssid)") { [unowned self] q in
            if joining == n.ssid {
                return PanelResults([PanelItem(title: "Joining \(n.ssid)", iconPath: nil, keepsOpen: true, busy: true) {}])
            }
            var rows: [PanelItem] = []
            if let problem = problems[n.ssid] {
                rows.append(PanelItem(title: problem, iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {})
            }
            if q.isEmpty {
                if rows.isEmpty { rows.append(PanelItem(title: "Type the password for \(n.ssid)", iconPath: nil, symbol: "lock", keepsOpen: true) {}) }
            } else {
                // The title never repeats the password, so it is on screen only in the search field.
                rows.insert(PanelItem(title: "Join \(n.ssid)", iconPath: nil, symbol: host.symbol(Self.qualified("join"), "wifi"),
                                      kind: ItemKind(label: "\(q.count) characters", standalone: true), keepsOpen: true) { [unowned self] in
                    join(n, password: q)
                }, at: 0)
            }
            return PanelResults(rows)
        } onClose: { [unowned self] in
            problems[n.ssid] = nil
            host.show(listMode, "")
        }
    }

    // MARK: Joining

    private func join(_ n: WiFi.Network, password: String?) {
        guard joining == nil else { return }
        joining = n.ssid
        problems[n.ssid] = nil
        host.refresh(Self.listName)
        host.refresh(Self.passwordName)
        Task {
            let ssid = n.ssid
            let error = await Task.detached(priority: .userInitiated) { Self.associate(ssid, password: password) }.value
            joining = nil
            if let error {
                NSLog("raymarch: wifi: joining \(ssid): \(error)")
                if password != nil {
                    problems[ssid] = "Couldn't join \(ssid). Check the password"
                    host.refresh(Self.passwordName)
                } else if n.secure && !n.enterprise {
                    // The saved password is gone or wrong: ask for one.
                    problems[ssid] = "Couldn't join \(ssid) with the saved password. Type it"
                    host.show(passwordMode(n), "")
                } else {
                    problems[ssid] = "Couldn't join"
                    host.refresh(Self.listName)
                }
                return
            }
            joined = ssid
            if case .loaded(let list) = state {
                state = .loaded(WiFi.list(list, known: Set(list.filter(\.known).map(\.ssid)).union([ssid]), current: ssid))
            }
            host.show(listMode, "")
            watch()
        }
    }

    /// Joins the strongest access point of a network; nil when it worked, else why not. With no password
    /// macOS uses the one it saved.
    private nonisolated static func associate(_ ssid: String, password: String?) -> String? {
        guard let iface = CWWiFiClient.shared().interface() else { return "no Wi-Fi interface" }
        do {
            let cached = iface.cachedScanResults()?.filter { $0.ssid == ssid } ?? []
            let found = cached.isEmpty ? Array(try iface.scanForNetworks(withName: ssid)) : Array(cached)
            guard let network = found.max(by: { $0.rssiValue < $1.rssiValue }) else { return "not in range" }
            try iface.associate(to: network, password: password)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
