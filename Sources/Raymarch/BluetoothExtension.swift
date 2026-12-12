import AppKit
import CoreBluetooth
import IOBluetooth
import RaymarchCore

@MainActor
final class BluetoothExtension: NSObject, LauncherExtension, @preconcurrency IOBluetoothDeviceInquiryDelegate, @preconcurrency CBCentralManagerDelegate {
    static let id = "bluetooth"
    private static let listName = "bluetooth-devices"
    private let host: ExtensionHost
    private var enabled = false
    private var showing = false
    private var snapshot: Snapshot?
    private var inquiry: IOBluetoothDeviceInquiry?
    private var authorizationManager: CBCentralManager?
    private var permissionToken: UUID?
    private var scanTimer: Timer?
    private var discoveryFailed = false
    private var nearby: [String: (device: Bluetooth.Device, seen: Date)] = [:]
    private var loading = false
    private var changing: Bluetooth.Device?
    private var problem: (device: Bluetooth.Device, message: String)?
    private var batteries: [String: String] = [:]
    private var batteryTask: Task<Void, Never>?

    private struct Snapshot: Sendable {
        var powerOff: Bool
        var devices: [Bluetooth.Device]
    }

    init(host: ExtensionHost) { self.host = host }

    func apply(_ settings: ExtensionSettings) throws { enabled = true }

    func disable() {
        enabled = false
        panelDidClose()
    }

    func panelDidClose() {
        showing = false
        authorizationManager?.delegate = nil
        authorizationManager = nil
        permissionToken = nil
        scanTimer?.invalidate()
        scanTimer = nil
        stopInquiry()
        nearby.removeAll()
        discoveryFailed = false
        batteryTask?.cancel()
    }

    var commands: [Command] {
        [Command(id: "devices", title: "devices", keepsOpen: true) { [unowned self] in open() }]
    }

    private func open() {
        host.present(listMode, "")
        if let panel = PermissionSession.shared.panel, !panel.isVisible || panel.mode.name != Self.listName { return }
        showing = true
        if CBManager.authorization == .notDetermined { permissionToken = PermissionSession.shared.begin() }
        authorizationManager = CBCentralManager(delegate: self, queue: .main,
                                               options: [CBCentralManagerOptionShowPowerAlertKey: false])
        if CBManager.authorization == .allowedAlways { startDiscovery() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === authorizationManager, showing, CBManager.authorization != .notDetermined else { return }
        PermissionSession.shared.dialogFinished(permissionToken)
        permissionToken = nil
        if CBManager.authorization == .allowedAlways {
            if scanTimer == nil { startDiscovery() }
        } else {
            scanTimer?.invalidate()
            scanTimer = nil
            stopInquiry()
        }
        host.refresh(Self.listName)
    }

    private func startDiscovery() {
        load()
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.discover() }
        }
    }

    private var listMode: PanelMode {
        PanelMode(name: Self.listName, placeholder: "find a Bluetooth device") { [unowned self] query in
            guard enabled else { return PanelResults([message("Bluetooth devices are disabled", symbol: "xmark.circle")]) }
            switch CBManager.authorization {
            case .denied, .restricted:
                return PanelResults([PanelItem(title: "Bluetooth access is off", iconPath: nil, symbol: "hand.raised",
                                               keepsOpen: true, launchTitle: "Open Bluetooth Privacy Settings") {
                    PermissionSession.shared.settings("Privacy_Bluetooth") {
                        CBManager.authorization == .allowedAlways ? "Bluetooth enabled" : "Bluetooth access is off"
                    }
                }])
            case .notDetermined: return PanelResults([message("Waiting for Bluetooth permission…", busy: true)])
            default: break
            }
            guard let snapshot else { return PanelResults([message("Loading Bluetooth devices…", busy: true)]) }
            if snapshot.powerOff { return PanelResults([message("Bluetooth is off", symbol: "antenna.radiowaves.left.and.right.slash")]) }
            let pairedIDs = Set(snapshot.devices.map(\.address))
            let discovered = Bluetooth.sorted(nearby.values.map(\.device).filter { !pairedIDs.contains($0.address) })
            var rows: [PanelItem] = []
            var ids: [String] = []
            var groups: [(start: Int, title: String)] = []
            @MainActor func section(_ title: String, _ devices: [Bluetooth.Device], empty: String) {
                let matches = query.isEmpty ? devices : Fuzzy.rank(query, devices, limit: .max, name: \.name)
                guard !matches.isEmpty || query.isEmpty else { return }
                groups.append((rows.count, title))
                if matches.isEmpty {
                    rows.append(message(empty))
                    ids.append(title)
                } else {
                    rows += matches.map(row)
                    ids += matches.map(\.address)
                }
            }
            section("Paired Devices", snapshot.devices, empty: "No paired devices")
            section("Nearby Devices", discovered, empty: discoveryFailed ? "Nearby discovery unavailable" : "Looking for nearby devices…")
            return PanelResults(count: rows.count, selectionIDs: ids, groups: groups) { rows[$0] }
        } onClose: { [unowned self] in host.root("") } onLeave: { [unowned self] in panelDidClose() }
    }

    private func stopInquiry() {
        inquiry?.delegate = nil
        inquiry?.stop()
        inquiry = nil
    }

    private func discover() {
        guard showing, !loading, snapshot?.powerOff == false else { return }
        let count = nearby.count
        nearby = nearby.filter { $0.value.device.connected || Date().timeIntervalSince($0.value.seen) < 30 }
        if nearby.count != count { host.refresh(Self.listName) }
        guard inquiry == nil, let next = IOBluetoothDeviceInquiry(delegate: self) else { return }
        next.searchType = UInt32(kIOBluetoothDeviceSearchClassic.rawValue | kIOBluetoothDeviceSearchLE.rawValue)
        next.inquiryLength = 3
        next.updateNewDeviceNames = false
        inquiry = next
        let failed = next.start() != kIOReturnSuccess
        if failed { stopInquiry() }
        if discoveryFailed != failed {
            discoveryFailed = failed
            host.refresh(Self.listName)
        }
    }

    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard showing, sender === inquiry, let device, let found = Self.describe(device) else { return }
        let previous = nearby.updateValue((found, Date()), forKey: found.address)
        if previous?.device.name != found.name || previous?.device.connected != found.connected {
            host.refresh(Self.listName)
        }
    }

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        guard sender === inquiry else { return }
        inquiry = nil
        discoveryFailed = error != kIOReturnSuccess
        host.refresh(Self.listName)
    }

    private func message(_ title: String, symbol: String? = nil, busy: Bool = false) -> PanelItem {
        PanelItem(title: title, iconPath: nil, symbol: symbol, keepsOpen: true, busy: busy) {}
    }

    private func row(_ device: Bluetooth.Device) -> PanelItem {
        let busy = changing?.address == device.address
        let failure = problem?.device.address == device.address ? problem?.message : nil
        var label = device.connected ? "Connected" : "Disconnected"
        let actionTitle = device.connected ? "Disconnect" : "Connect"
        let progressTitle = device.connected ? "Disconnecting…" : "Connecting…"
        if busy { label = progressTitle }
        if device.connected, let key = Bluetooth.addressKey(device.address), let battery = batteries[key] {
            label += " · \(battery)"
        }
        if let failure { label = "\(failure) · \(label)" }
        return PanelItem(title: device.name, iconPath: nil, symbol: failure == nil ? device.symbol : "xmark.octagon",
                         kind: ItemKind(label: label, standalone: true), keepsOpen: true, busy: busy,
                         launchTitle: busy ? progressTitle : actionTitle) { [unowned self] in
            load(changing: device)
        }
    }

    /// Serialize scans and changes. The Bluetooth calls can block, so keep them off the panel's thread.
    private func load(changing device: Bluetooth.Device? = nil) {
        guard enabled, !loading else { return }
        loading = true
        stopInquiry()
        changing = device
        problem = nil
        batteryTask?.cancel()
        if let device {
            if let key = Bluetooth.addressKey(device.address) { batteries[key] = nil }
        } else {
            batteries = [:]
        }
        host.refresh(Self.listName)
        Task {
            let (result, failure, updated) = await Task.detached(priority: .userInitiated) {
                let failure = device.flatMap { Self.setConnection($0) }
                return (Self.scan(), failure, device.flatMap { IOBluetoothDevice(addressString: $0.address) }.flatMap { Self.describe($0) })
            }.value
            loading = false
            changing = nil
            snapshot = result
            guard showing, enabled else { return }
            if let updated, device != nil { nearby[updated.address] = (updated, Date()) }
            discover()
            if let device, let failure { problem = (device, failure) }
            host.refresh(Self.listName)
            if enabled, showing, !result.powerOff, result.devices.contains(where: \.connected) {
                loadBatteries()
            }
        }
    }

    private func loadBatteries() {
        batteryTask = Task {
            let result = await Task.detached(priority: .utility) { Self.readBatteries() }.value
            guard !Task.isCancelled else { return }
            batteries = result
            host.refresh(Self.listName)
        }
    }

    private nonisolated static func scan() -> Snapshot {
        let powerOff = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateOFF
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let devices = paired.compactMap { describe($0, powerOff: powerOff) }
        return Snapshot(powerOff: powerOff, devices: Bluetooth.sorted(devices))
    }

    private nonisolated static func describe(_ device: IOBluetoothDevice, powerOff: Bool = false) -> Bluetooth.Device? {
        guard let address = device.addressString else { return nil }
        let name = device.name.flatMap { $0.isEmpty ? nil : $0 } ?? address
        return Bluetooth.Device(address: address, name: name, connected: !powerOff && device.isConnected(),
                                major: Int(device.deviceClassMajor), minor: Int(device.deviceClassMinor))
    }

    private nonisolated static func setConnection(_ device: Bluetooth.Device) -> String? {
        let connect = !device.connected
        let failure = connect ? "Connection attempt failed" : "Could not disconnect"
        guard let target = IOBluetoothDevice(addressString: device.address) else { return failure }
        if target.isConnected() == connect { return nil }
        let status = connect ? target.openConnection() : target.closeConnection()
        if status == kIOReturnSuccess || target.isConnected() == connect { return nil }
        NSLog("raymarch: Bluetooth %@ returned 0x%08x", connect ? "connect" : "disconnect", UInt32(bitPattern: status))
        return failure
    }

    private nonisolated static func readBatteries() -> [String: String] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "-timeout", "5", "SPBluetoothDataType"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? Bluetooth.batteryLabels(from: data) : [:]
        } catch {
            return [:]
        }
    }
}
