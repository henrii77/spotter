import AppKit
import RaymarchCore
import VaultKit

/// Raymarch's own password manager (the Vault submodule): entries sealed on disk with a key that the
/// master password opens, and synced between your devices inside the tailnet. passwords:search lists the
/// entries; Enter pastes the password, as keepassxc:search does, and ⌘↩ (open_in_app) pastes the user name
/// (paste_other). passwords:username pastes the user name, and ⌘↩ the password.
/// The vault's key lives in the keychain, so the master password is asked for once on each device.
/// The browser extension (passwords:browser_setup) asks this app for the logins of a page through a socket
/// that only this user can open; passwords:sites lists the pages where it filled one.
@MainActor
final class PasswordsExtension: LauncherExtension {
    static let id = "passwords"
    private static let searchName = "passwords", statusName = "passwords-status", sitesName = "passwords-sites"
    private static let keychainService = "Raymarch Vault"

    private let host: ExtensionHost
    private var directory = Vault.defaultDirectory
    private var paste = true
    /// paste_other: ⌘↩ (keybinds.open_in_app) on an entry pastes the other field.
    private var pasteOther = true
    private var clearAfter = 30.0
    private var placeholder = ""
    private var syncs = true
    private var port = Sync.defaultPort
    private var interval = 300.0
    private var keepassxcDatabase = "", keepassxcKeyFile = ""
    private var browser = true
    /// audit_plaintext: passwords:audit shows the passwords, and asks for the master password each time it opens.
    private var auditPlaintext = true
    /// The master password was typed for passwords:audit since the launcher opened.
    private var auditUnlocked = false

    private var vault: Vault?
    /// The vault's entries that are not deleted, by title.
    private var entries: [Entry] = []

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        let dir = try s.path("dir")
        let url = dir.isEmpty ? Vault.defaultDirectory : URL(fileURLWithPath: dir)
        let p = try s.int("port")
        guard (1024...65535).contains(p) else { throw ConfigError("'extensions.passwords.port' must be from 1024 to 65535") }
        let on = try s.bool("sync")
        let every = try s.double("sync_interval")
        if url != directory || UInt16(p) != port || on != syncs || every != interval { close() }
        directory = url
        port = UInt16(p)
        syncs = on
        interval = every
        paste = try s.bool("paste")
        pasteOther = try s.bool("paste_other")
        clearAfter = try s.double("clear_after")
        placeholder = try s.string("placeholder")
        keepassxcDatabase = try s.path("keepassxc_database")
        keepassxcKeyFile = try s.path("keepassxc_key_file")
        browser = try s.bool("browser")
        auditPlaintext = try s.bool("audit_plaintext")
        var keys: [String: [String]] = [:]
        for action in BrowserBridge.defaultKeys.keys {
            keys[action] = try s.strings("browser_" + action).map { text in
                guard let combo = try KeyCombo(parsing: text).configString else { throw ConfigError("'\(text)' can't be a key of 'extensions.passwords.browser_\(action)'") }
                return combo
            }
        }
        var theme: [String: String] = [:]
        if try s.bool("browser_theme") {
            let a = host.appearance()
            theme = a.browserTheme(family: a.font.isEmpty ? "" : NSFont(name: a.font, size: a.fontSize)?.familyName ?? "")
        }
        browserSettings.set(BrowserSettings(keys: keys, theme: theme))
        if browser { startBridge() } else { stopBridge() }
        // With the key in the keychain the vault opens with no question, so it syncs from the start.
        _ = unlockSaved()
    }

    func panelDidClose() { auditUnlocked = false }

    func disable() {
        close()
        stopBridge()
    }

    var commands: [Command] {
        [Command(id: "search", title: "search", keepsOpen: true) { [unowned self] in open(.password) },
         Command(id: "username", title: "username", keepsOpen: true) { [unowned self] in open(.username) },
         Command(id: "add", title: "add", keepsOpen: true) { [unowned self] in add() },
         Command(id: "sync", title: "sync", keepsOpen: true) { [unowned self] in showSync() },
         Command(id: "import", title: "import", keepsOpen: true) { [unowned self] in chooseImport() },
         Command(id: "browser_setup", title: "browser_setup", keepsOpen: true) { [unowned self] in browserSetup() },
         Command(id: "sites", title: "sites", keepsOpen: true) { [unowned self] in showSites() },
         Command(id: "audit", title: "audit", keepsOpen: true) { [unowned self] in openAudit() },
         Command(id: "lock", title: "lock", keepsOpen: true) { [unowned self] in lock() }]
    }

    // MARK: Search

    private enum Field { case password, username }
    private var field = Field.password

    private func open(_ f: Field) {
        guard unlockSaved() else {
            ready { [unowned self] in
                field = f
                host.show(searchMode, "")
            }
            return
        }
        field = f
        host.present(searchMode, "")
        if let last = lastSync, Date().timeIntervalSince(last) < 30 {} else { sync() }
    }

    private var searchMode: PanelMode {
        PanelMode(name: Self.searchName, placeholder: placeholder) { [unowned self] q in
            guard vault != nil else {
                return PanelResults([PanelItem(title: "The vault is locked", iconPath: nil, symbol: "lock",
                                               kind: ItemKind(label: "Unlock", standalone: true), keepsOpen: true) { [unowned self] in
                    ready { [unowned self] in host.show(searchMode, "") }
                }])
            }
            if entries.isEmpty {
                return PanelResults([
                    PanelItem(title: "The vault is empty", iconPath: nil, symbol: "tray", keepsOpen: true) {},
                    PanelItem(title: "Import from KeePassXC", iconPath: nil, symbol: "square.and.arrow.down", keepsOpen: true) { [unowned self] in importKeePassXC() },
                    PanelItem(title: "Import from Proton Pass", iconPath: nil, symbol: "square.and.arrow.down.on.square", keepsOpen: true) { [unowned self] in importProtonPass() },
                    PanelItem(title: "Import from Apple Passwords", iconPath: nil, symbol: "apple.logo", keepsOpen: true) { [unowned self] in importApplePasswords() },
                ])
            }
            let shown = PasswordList.search(q, entries: entries, title: \.title, username: \.username)
            let wanted = field
            // A row shows what Enter pastes.
            let symbol = wanted == .password ? "key" : "person"
            return PanelResults(count: shown.count) { [unowned self] i in
                let e = shown[i]
                let title = PasswordList.entryTitle(e.title, url: e.url, username: e.username)
                let text = wanted == .password ? e.password : e.username
                var item = PanelItem(title: title, iconPath: nil, symbol: symbol,
                                     kind: e.username.isEmpty || e.username == title ? .password : ItemKind(label: e.username, standalone: true), requiresPasteAccess: paste) { [unowned self] in
                    fill(text, paste: paste)
                }
                // The copy keybind (⌘C) copies the same text and does not paste it.
                if !text.isEmpty {
                    item.copy = (wanted == .password ? "Copy Password" : "Copy User Name", { [unowned self] in fill(text, paste: false) })
                }
                // ⌘↩ (open_in_app) pastes the other field: the user name from passwords:search.
                let other = wanted == .password ? e.username : e.password
                if pasteOther, !other.isEmpty {
                    let verb = paste ? "Paste" : "Copy"
                    item.openInApp = (wanted == .password ? "\(verb) User Name" : "\(verb) Password", { [unowned self] in fill(other, paste: paste) })
                }
                return item
            }
        } onClose: { [unowned self] in
            host.root("")
        }
    }

    private func fill(_ text: String, paste: Bool) {
        guard !text.isEmpty else { return }
        SecretClipboard.copy(text, clearAfter: clearAfter)
        if paste { host.paste() }
    }

    private func reload() {
        entries = vault?.entries ?? []
        host.refresh(Self.searchName)
    }

    // MARK: Unlocking

    private var prompt: PanelPrompt { PanelPrompt(host: host) }

    /// Runs 'then' with the vault open. A locked one asks for the master password first, in the
    /// launcher; with no vault on this device, the setup starts and 'then' does not run.
    private func ready(_ then: @escaping () -> Void) {
        if unlockSaved() { then(); return }
        if Vault.header(at: directory) == nil { setUp(); return }
        askUnlock("Spotter keeps the vault's key in your keychain. This is asked once.", then)
    }

    /// Opens the vault with the key in the keychain; false when the key is not there.
    private func unlockSaved() -> Bool {
        if vault != nil { return true }
        guard let header = Vault.header(at: directory),
              let saved = Keychain.read(service: Self.keychainService, account: header.id.uuidString),
              let key = Data(base64Encoded: saved), let v = try? Vault.open(at: directory, key: key) else { return false }
        use(v)
        return true
    }

    private func askUnlock(_ info: String, _ then: @escaping () -> Void) {
        prompt.ask("Unlock the vault", info, [.secret("Master password")], button: "Unlock") { [unowned self] typed in
            do {
                use(try Vault.unlock(at: directory, password: typed[0]), remember: true)
                then()
            } catch VaultError.wrongPassword {
                askUnlock("Wrong master password. Try again.", then)
            } catch {
                failed("The vault did not open: \(error)") { [unowned self] in askUnlock("Type the master password again.", then) }
            }
        }
    }

    private func use(_ v: Vault, remember: Bool = false) {
        if remember { Keychain.save(v.keyData.base64EncodedString(), service: Self.keychainService, account: v.header.id.uuidString) }
        if v.damaged > 0 { NSLog("raymarch: passwords: \(v.damaged) entry files did not open") }
        vault = v
        shared.set(v)
        entries = v.entries
        startSyncing()
    }

    /// Stops the sync and forgets the open vault; the key stays in the keychain.
    private func close() {
        timer?.cancel()
        timer = nil
        server?.stop()
        server = nil
        serverAddress = ""
        vault = nil
        shared.set(nil)
        entries = []
        lastSync = nil
        results = []
    }

    private func lock() {
        if let header = Vault.header(at: directory) { Keychain.delete(service: Self.keychainService, account: header.id.uuidString) }
        close()
        show([Row(title: "The vault is locked: the next use asks for the master password", symbol: "lock")])
    }

    private var settingUp = false

    /// No vault on this device: joins the one another device has, or makes a new one.
    private func setUp() {
        guard !settingUp else { return }
        settingUp = true
        show([Row(title: "Looking for a vault on your other devices…", busy: true)])
        let port = port
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> (Tailnet.Device, VaultHeader)? in
                guard let status = Tailnet.status() else { return nil }
                return await withTaskGroup(of: (Tailnet.Device, VaultHeader)?.self) { group in
                    for d in status.peers where d.online {
                        group.addTask { (try? await SyncClient.header(host: d.address, port: port, timeout: 3)).map { (d, $0) } }
                    }
                    for await hit in group { if let hit { group.cancelAll(); return hit } }
                    return nil
                }
            }.value
            settingUp = false
            guard vault == nil, Vault.header(at: directory) == nil else { return }
            if let (device, header) = found { join(header, of: device) } else { create() }
        }
    }

    private func noVault() {
        show([Row(title: "No vault on this device", symbol: "lock", label: "Set up") { [unowned self] in setUp() }])
    }

    private func join(_ header: VaultHeader, of device: Tailnet.Device, _ info: String? = nil) {
        prompt.ask("Join the vault of \(device.name)", info ?? "\(device.name) has a vault. Type its master password to use it on this device too.",
                   [.secret("Master password")], button: "Join", cancel: { [unowned self] in noVault() }) { [unowned self] typed in
            do {
                use(try Vault.adopt(header, at: directory, password: typed[0]), remember: true)
                host.show(searchMode, "")
                sync()
            } catch VaultError.wrongPassword {
                join(header, of: device, "Wrong master password. Try again.")
            } catch {
                failed("\(error)", more: [Row(title: "Look for a vault again", symbol: "arrow.clockwise") { [unowned self] in setUp() }]) { [unowned self] in
                    join(header, of: device)
                }
            }
        }
    }

    private func create(_ info: String? = nil) {
        let first = "None of your other devices that are on has a vault. This makes a new one. If another device has one, close this and wake that device. Choose a master password. It can't be recovered."
        prompt.ask("Make a new vault", info ?? first, [.secret("Master password"), .secret("Master password again")], button: "Make",
                   cancel: { [unowned self] in noVault() }) { [unowned self] typed in
            guard typed[0] == typed[1] else { create("The two did not match. Try again."); return }
            do {
                use(try Vault.create(at: directory, password: typed[0]), remember: true)
                host.show(searchMode, "")
            } catch {
                // A vault that showed up in the meantime (VaultError.exists) is unlocked or joined by the setup.
                failed("\(error)", more: [Row(title: "Look for a vault again", symbol: "arrow.clockwise") { [unowned self] in
                    ready { [unowned self] in host.show(searchMode, "") }
                }]) { [unowned self] in create() }
            }
        }
    }

    // MARK: Adding

    private func add() {
        ready { [unowned self] in
            prompt.ask("New vault entry", "The password is a new random one. Type over it to use another.",
                       [.text("Title"), .text("User name"), .text("Address (optional)"), .text("Password", PasswordGenerator.make())],
                       button: "Add", symbol: "plus.rectangle.on.rectangle") { [unowned self] typed in
                guard let vault else { return }
                guard !typed[0].isEmpty || !typed[1].isEmpty else {
                    show([Row(title: "Not added: an entry needs a title or a user name", symbol: "xmark.octagon")])
                    return
                }
                do {
                    let e = try vault.save(Entry(title: typed[0], username: typed[1], password: typed[3], url: typed[2]))
                    reload()
                    SecretClipboard.copy(e.password, clearAfter: clearAfter)
                    show([Row(title: "Added \(e.title); its password is on the clipboard", symbol: "checkmark.circle")])
                    sync()
                } catch {
                    show([Row(title: "\(error)", symbol: "xmark.octagon")])
                }
            }
        }
    }

    // MARK: Importing

    /// The password managers an import can read; Enter on one starts its import.
    private func chooseImport() {
        ready { [unowned self] in
            show([Row(title: "KeePassXC", symbol: "square.and.arrow.down", label: "A .kdbx database") { [unowned self] in importKeePassXC() },
                  Row(title: "Proton Pass", symbol: "square.and.arrow.down.on.square", label: "Settings › Export, no passphrase") { [unowned self] in importProtonPass() },
                  Row(title: "Apple Passwords", symbol: "apple.logo", label: "File › Export All Passwords to File") { [unowned self] in importApplePasswords() }],
                 placeholder: "import passwords from")
        }
    }

    private func importKeePassXC() {
        ready { [unowned self] in
            if !keepassxcDatabase.isEmpty { importKeePassXC(keepassxcDatabase, keyFile: keepassxcKeyFile) } else { chooseKeePassXC() }
        }
    }

    private func chooseKeePassXC() {
        prompt.file("Choose the KeePassXC database", types: ["kdbx"], button: "Import") { [unowned self] in
            importKeePassXC($0.path, keyFile: keepassxcKeyFile)
        }
    }

    /// Copies the database in. 'password': nil takes the one keepassxc:search saved, else asks.
    /// A failure shows the ways on: the password again, another key file, another database.
    private func importKeePassXC(_ database: String, keyFile: String, password: String? = nil) {
        let name = (database as NSString).lastPathComponent
        let saved = password == nil ? Keychain.read(service: KeePassXCExtension.keychainService, account: database) : nil
        guard let used = password ?? saved else {
            askKeePassXC(database, keyFile: keyFile, "Its entries are copied into the vault. The database stays as it is.")
            return
        }
        take("Reading \(name)…", from: name, read: { try Importer.keepassxc(database: database, keyFile: keyFile, password: used) }) { [unowned self] error in
            if error as? VaultError == .wrongPassword {
                let key = keyFile.isEmpty ? "" : " The key file is \((keyFile as NSString).lastPathComponent); close this to choose another."
                askKeePassXC(database, keyFile: keyFile, (saved != nil ? "The master password that keepassxc:search saved did not open \(name). Type it." : "Wrong master password. Try again.") + key)
                return
            }
            keepassxcWays(database, keyFile: keyFile, "\(error)") { [unowned self] in importKeePassXC(database, keyFile: keyFile, password: used) }
        }
    }

    private func askKeePassXC(_ database: String, keyFile: String, _ info: String) {
        let name = (database as NSString).lastPathComponent
        prompt.ask("Unlock \(name)", info, [.secret("Master password of \(name)")], button: "Import",
                   cancel: { [unowned self] in keepassxcWays(database, keyFile: keyFile, "\(name) was not imported") }) { [unowned self] typed in
            importKeePassXC(database, keyFile: keyFile, password: typed[0])
        }
    }

    /// What went wrong with the database, then each way to go on with it.
    private func keepassxcWays(_ database: String, keyFile: String, _ problem: String, retry: (() -> Void)? = nil) {
        let name = (database as NSString).lastPathComponent
        var ways = [Row(title: "Type the master password of \(name)", symbol: "key") { [unowned self] in
            askKeePassXC(database, keyFile: keyFile, "Its entries are copied into the vault. The database stays as it is.")
        }, Row(title: "Choose a key file for \(name)", symbol: "doc",
               label: keyFile.isEmpty ? "None now" : (keyFile as NSString).lastPathComponent) { [unowned self] in
            prompt.file("Choose the key file of \(name)", types: [], button: "Use",
                        cancel: { [unowned self] in keepassxcWays(database, keyFile: keyFile, problem, retry: retry) }) { [unowned self] in
                importKeePassXC(database, keyFile: $0.path)
            }
        }]
        if !keyFile.isEmpty {
            ways.append(Row(title: "Try with no key file", symbol: "doc.badge.minus") { [unowned self] in importKeePassXC(database, keyFile: "") })
        }
        ways.append(Row(title: "Choose another database", symbol: "folder") { [unowned self] in chooseKeePassXC() })
        failed(problem, more: ways, retry: retry)
    }

    private func importProtonPass() {
        ready { [unowned self] in
            prompt.file("Choose the Proton Pass export", "In Proton Pass: Settings › Export, with no passphrase.",
                        types: ["zip", "json", "csv"], button: "Import") { [unowned self] url in
                take("Reading \(url.lastPathComponent)…", from: "Proton Pass", plainFile: url, read: { try Importer.protonPass(file: url) }) { [unowned self] error in
                    failed("\(error)", more: [Row(title: "Choose another file", symbol: "folder") { [unowned self] in importProtonPass() }])
                }
            }
        }
    }

    private func importApplePasswords() {
        ready { [unowned self] in
            prompt.file("Choose the Passwords export", "In Passwords: File › Export All Passwords to File.", types: ["csv"], button: "Import") { [unowned self] url in
                take("Reading \(url.lastPathComponent)…", from: "Apple Passwords", plainFile: url, read: { try Importer.applePasswords(file: url) }) { [unowned self] error in
                    failed("\(error)", more: [Row(title: "Choose another file", symbol: "folder") { [unowned self] in importApplePasswords() }])
                }
            }
        }
    }

    /// Reads another password manager off the main thread and adds what the vault does not have.
    /// 'failed' gets the error, to show the ways on from it.
    private func take(_ doing: String, from source: String, plainFile: URL? = nil, read: @escaping @Sendable () throws -> Importer.Result,
                      failed: @escaping (Error) -> Void) {
        show([Row(title: doing, busy: true)])
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { Result { try read() } }.value
            // The vault was locked in the meantime.
            guard let vault else { host.show(searchMode, ""); return }
            do {
                let found = try outcome.get()
                let r = try vault.importEntries(found.entries)
                reload()
                var rows = [Row(title: "Imported \(r.added) from \(source)", symbol: "checkmark.circle",
                                label: Self.counts(present: r.present, skipped: found.skipped))]
                if let plainFile {
                    rows.append(Row(title: "\(plainFile.lastPathComponent) holds your passwords in the clear", symbol: "exclamationmark.triangle",
                                    label: "Move to Trash") {
                        try? FileManager.default.trashItem(at: plainFile, resultingItemURL: nil)
                        self.show([rows[0], Row(title: "Moved to the Trash; empty it to finish", symbol: "trash")])
                    })
                }
                show(rows)
                if r.added > 0 { sync() }
            } catch {
                NSLog("raymarch: passwords: import from \(source): \(error)")
                failed(error)
            }
        }
    }

    private static func counts(present: Int, skipped: Int) -> String {
        var parts: [String] = []
        if present > 0 { parts.append("\(present) were here already") }
        if skipped > 0 { parts.append("\(skipped) left out") }
        return parts.joined(separator: ", ")
    }

    // MARK: Audit

    private static let auditName = "passwords-audit", findingName = "passwords-finding"

    private static func symbol(_ k: Audit.Kind) -> String {
        switch k {
        case .duplicate: return "doc.on.doc"
        case .outdated: return "clock.arrow.circlepath"
        case .reused: return "arrow.triangle.branch"
        case .empty: return "circle.dashed"
        case .weak: return "exclamationmark.shield"
        case .unused: return "moon.zzz"
        }
    }

    /// passwords:audit. With audit_plaintext it shows the passwords, so the master password is asked
    /// for first, each time the launcher opens it, even with the vault's key in the keychain.
    private func openAudit() {
        guard auditPlaintext else { showAudit(); return }
        // A locked vault asks for the master password to open, which is enough.
        guard unlockSaved() else { ready { [unowned self] in auditUnlocked = true; showAudit() }; return }
        askAuditPassword("passwords:audit shows the passwords in plain text.")
    }

    private func askAuditPassword(_ info: String) {
        prompt.ask("Unlock the audit", info, [.secret("Master password")], button: "Unlock", symbol: "checklist",
                   cancel: { [unowned self] in host.root("") }) { [unowned self] typed in
            do {
                _ = try Vault.unlock(at: directory, password: typed[0])
                auditUnlocked = true
                showAudit()
            } catch VaultError.wrongPassword {
                askAuditPassword("Wrong master password. Try again.")
            } catch {
                failed("The vault did not open: \(error)") { [unowned self] in askAuditPassword("Type the master password again.") }
            }
        }
    }

    /// Whether the audit shows passwords in plain text now.
    private var showsPlaintext: Bool { auditPlaintext && auditUnlocked }

    /// Lists what to clean up: copies, old passwords of a login, reused, empty, weak and unused entries.
    /// Enter on one shows its entries.
    private func showAudit(_ query: String = "") {
        guard unlockSaved(), let vault else { ready { [unowned self] in showAudit() }; return }
        let found = vault.audit()
        host.show(PanelMode(name: Self.auditName, placeholder: "passwords to clean up") { [unowned self] q in
            let shown = q.trimmingCharacters(in: .whitespaces).isEmpty ? found
                : Fuzzy.rank(q, found, limit: .max, name: { "\($0.kind.title) \($0.subject) " + $0.entries.map { $0.title + " " + $0.username }.joined(separator: " ") })
            if shown.isEmpty {
                return PanelResults([PanelItem(title: found.isEmpty ? "Nothing to clean up" : "Nothing matches", iconPath: nil,
                                               symbol: "checkmark.circle", keepsOpen: true) {}])
            }
            return PanelResults(count: shown.count) { [unowned self] i in
                let f = shown[i]
                let label = f.entries.count > 1 ? "\(f.kind.title) · \(f.entries.count)" : f.kind.title
                return PanelItem(title: f.subject, iconPath: nil, symbol: Self.symbol(f.kind),
                                 kind: ItemKind(label: label, standalone: true), keepsOpen: true) { [unowned self] in
                    showFinding(f, back: q)
                }
            }
        } onClose: { [unowned self] in
            host.root("")
        }, query)
    }

    /// The entries of one finding beside their details, the one filled or changed last first. Enter shows
    /// what can be done with one; ⌘C copies its password and ⌘↩ opens its site, to try it there.
    private func showFinding(_ f: Audit.Finding, back: String) {
        guard let vault else { showAudit(); return }
        // The entries still here; one deleted from another view or device is gone.
        let list = f.entries.compactMap { vault.entry($0.id) }
        guard !list.isEmpty else { showAudit(back); return }
        // Each distinct password gets a letter, so the details say which entries have the same one.
        let letters = PasswordList.auditLetters(list.map(\.password))
        let dates = RelativeDateTimeFormatter()
        func when(_ ms: Int64) -> String { dates.localizedString(for: Date(timeIntervalSince1970: Double(ms) / 1000), relativeTo: Date()) }
        host.show(PanelMode(name: Self.findingName, placeholder: "\(f.kind.title): \(f.subject)", search: { [unowned self] _ in
            PanelResults(count: list.count) { [unowned self] i in
                let e = list[i]
                let use = vault.use(e.id)
                let name = PasswordList.entryTitle(e.title, url: e.url, username: e.username)
                var label = use.last.map { "filled " + when($0) } ?? "changed " + when(e.modified)
                if list.count > 1, f.kind != .reused { label = (i == 0 ? "likely current · " : "likely old · ") + label }
                var title = e.username.isEmpty || e.username == name ? name : "\(name) · \(e.username)"
                if showsPlaintext { title += "  ⟶  " + (e.password.isEmpty ? "(no password)" : e.password) }
                var item = PanelItem(title: title, iconPath: nil,
                                     symbol: i == 0 && list.count > 1 && f.kind != .reused ? "checkmark.seal" : "key",
                                     kind: ItemKind(label: label, standalone: true), keepsOpen: true,
                                     detail: { [unowned self] in auditDetail(e, use: use, letter: letters[e.password] ?? "", when: when) }) { [unowned self] in
                    entryActions(e, in: f, others: list.filter { $0.id != e.id }, back: back)
                }
                if !e.password.isEmpty { item.copy = ("Copy Password", { [unowned self] in fill(e.password, paste: false) }) }
                if let url = Self.siteURL(e) { item.openInApp = ("Open Site", { NSWorkspace.shared.open(url) }) }
                return item
            }
        }, onClose: { [unowned self] in
            showAudit(back)
        }, showsDetail: true), "")
    }

    /// The address to try an entry on: its own, else its title when that is a domain.
    private static func siteURL(_ e: Entry) -> URL? {
        if !e.url.isEmpty, let u = URL(string: e.url.contains("://") ? e.url : "https://" + e.url), u.host != nil { return u }
        return Site.host(of: e).flatMap { URL(string: "https://" + $0) }
    }

    private func auditDetail(_ e: Entry, use: Audit.Use, letter: String, when: (Int64) -> String) -> PanelDetail {
        let dates = DateFormatter()
        dates.dateStyle = .medium
        dates.timeStyle = .short
        func date(_ ms: Int64) -> String { dates.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) }
        var info: [(label: String, value: String, iconPath: String?)] = []
        info.append(("Title", e.title, nil))
        if !e.username.isEmpty { info.append(("User name", e.username, nil)) }
        if !e.url.isEmpty { info.append(("Address", e.url, nil)) }
        let strength = e.password.isEmpty ? "none" : Audit.weak(e.password) ? "weak" : "ok"
        info.append(("Password", e.password.isEmpty ? "none" : "\(letter) · \(e.password.count) characters · \(strength)", nil))
        if showsPlaintext, !e.password.isEmpty { info.append(("Plain text", e.password, nil)) }
        if !e.totp.isEmpty { info.append(("One-time codes", "yes", nil)) }
        info.append(("Changed", date(e.modified), nil))
        info.append(("Made", date(e.created), nil))
        info.append(("Filled", use.last.map { "\(when($0)), \(use.count) times" } ?? "never in the browser", nil))
        if !e.source.isEmpty { info.append(("From", e.group.isEmpty ? e.source : "\(e.source) · \(e.group)", nil)) }
        if let vault {
            for v in vault.history(e.id).prefix(3) { info.append(("Page", v.url, nil)) }
        }
        var text = e.notes.isEmpty ? "Same letter, same password. ⌘C copies the password; ⌘↩ opens the site to try it." : e.notes
        if showsPlaintext { text = (e.password.isEmpty ? "(no password)" : e.password) + "\n\n" + text }
        return PanelDetail(id: "audit-" + e.id.uuidString + (showsPlaintext ? "-plain" : ""), preview: .text(text), wrapsWords: true, information: info)
    }

    /// What can be done with one entry of a finding. Deleting asks again, since it reaches every device.
    private func entryActions(_ e: Entry, in f: Audit.Finding, others: [Entry], back: String) {
        let name = e.title.isEmpty ? e.username : e.username.isEmpty ? e.title : "\(e.title) · \(e.username)"
        let reopen = { [unowned self] in showFinding(f, back: back) }
        var rows: [Row] = []
        if !others.isEmpty, f.kind != .reused {
            rows.append(Row(title: "Keep this one, delete the other \(others.count)", symbol: "checkmark.seal") { [unowned self] in
                confirmDelete(others, "Delete the other \(others.count) of \(f.subject) on all your devices", then: reopen)
            })
        }
        rows.append(Row(title: "Delete \(name)", symbol: "trash") { [unowned self] in
            confirmDelete([e], "Delete \(name) on all your devices", then: reopen)
        })
        if let url = Self.siteURL(e) {
            rows.append(Row(title: "Open \(url.host ?? url.absoluteString)", symbol: "safari", label: "Try the password there") {
                NSWorkspace.shared.open(url)
            })
        }
        if !e.password.isEmpty {
            rows.append(Row(title: "Copy the password", symbol: "key", label: "Cleared after \(Int(clearAfter)) s") { [unowned self] in fill(e.password, paste: false) })
        }
        if !e.username.isEmpty {
            rows.append(Row(title: "Copy the user name", symbol: "person") { [unowned self] in fill(e.username, paste: false) })
        }
        rows.append(Row(title: "Back", symbol: "chevron.left", action: reopen))
        host.show(PanelMode(name: Self.statusName, placeholder: name) { _ in
            PanelResults(rows.map { r in
                PanelItem(title: r.title, iconPath: nil, symbol: r.symbol,
                          kind: r.label.isEmpty ? nil : ItemKind(label: r.label, standalone: true), keepsOpen: true) { r.action?() }
            })
        } onClose: { reopen() }, "")
    }

    private func confirmDelete(_ list: [Entry], _ question: String, then: @escaping () -> Void) {
        host.show(PanelMode(name: Self.statusName, placeholder: question) { [unowned self] _ in
            PanelResults([PanelItem(title: "No, keep \(list.count == 1 ? "it" : "them")", iconPath: nil, symbol: "xmark", keepsOpen: true) { then() },
                          PanelItem(title: question, iconPath: nil, symbol: "trash", kind: ItemKind(label: "Delete", standalone: true), keepsOpen: true) { [unowned self] in
                guard let vault else { return }
                do {
                    for e in list { try vault.delete(e.id) }
                    reload()
                    sync()
                    then()
                } catch {
                    failed("Not deleted: \(error)")
                }
            }])
        } onClose: { then() }, "")
    }

    // MARK: Browser

    /// The open vault, for the browser extension's requests; they come on other threads.
    private let shared = VaultBox()
    /// The extension's keys and look from the config, read from those threads too.
    private let browserSettings = SettingsBox()
    private var bridge: BrowserServer?

    /// Answers the browser extension. A locked vault answers too: it says that it is locked.
    private func startBridge() {
        guard bridge == nil else { return }
        let shared = shared, browserSettings = browserSettings
        // A login that the extension saved shows in the search at once and goes to the other devices.
        let b = BrowserServer(vault: { shared.get() }, changed: { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.sync()
            }
        }, settings: { browserSettings.get() })
        do {
            try b.start()
            bridge = b
        } catch {
            NSLog("raymarch: passwords: browser: \(error)")
        }
        // An installed extension gets the files of this version; the browser loads them at its next start.
        if Bundle.main.bundlePath.hasSuffix(".app"), FileManager.default.fileExists(atPath: ChromeExtension.defaultDirectory.path) {
            _ = try? ChromeExtension.write()
            _ = try? ChromeExtension.installHost(binary: Self.hostBinary)
        }
    }

    private func stopBridge() {
        bridge?.stop()
        bridge = nil
    }

    /// The browser starts this same program as the extension's host; main.swift sees the extension's origin.
    private static var hostBinary: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    private func browserSetup() {
        guard browser else { show([Row(title: "The browser extension is off (extensions.passwords.browser)", symbol: "xmark.octagon")]); return }
        do {
            let dir = try ChromeExtension.write()
            let browsers = try ChromeExtension.installHost(binary: Self.hostBinary)
            startBridge()
            let reveal = { NSWorkspace.shared.activateFileViewerSelecting([dir]) }
            reveal()
            show([Row(title: "1. In the browser, open chrome://extensions and turn on Developer mode", symbol: "1.circle", label: "Copy address") {
                      NSPasteboard.general.clearContents()
                      NSPasteboard.general.setString("chrome://extensions", forType: .string)
                  },
                  Row(title: "2. Click Load unpacked and choose the chrome-extension folder that Finder shows", symbol: "2.circle", label: "Show folder", action: reveal),
                  Row(title: "Spotter answers the extension in \(browsers.joined(separator: ", "))", symbol: "checkmark.circle")])
        } catch {
            show([Row(title: "\(error)", symbol: "xmark.octagon")])
        }
    }

    /// The pages where the extension filled a login, the last used first. Enter opens the page.
    private func showSites() {
        guard unlockSaved(), let vault else { ready { [unowned self] in showSites() }; return }
        let byID = Swift.Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var rows: [(visit: Visit, entry: Entry)] = []
        for (id, visits) in vault.allHistory {
            guard let e = byID[id] else { continue }
            for v in visits where !v.removed { rows.append((v, e)) }
        }
        rows.sort { a, b in a.visit.last != b.visit.last ? a.visit.last > b.visit.last : a.visit.url < b.visit.url }
        let dates = RelativeDateTimeFormatter()
        host.show(PanelMode(name: Self.sitesName, placeholder: "sites where a password was filled") { q in
            var shown = rows
            if !q.trimmingCharacters(in: .whitespaces).isEmpty {
                shown = Fuzzy.rank(q, rows, limit: .max, name: { "\($0.visit.url) \($0.entry.title) \($0.entry.username)" })
            }
            if shown.isEmpty {
                return PanelResults([PanelItem(title: rows.isEmpty ? "The browser extension filled no login yet" : "No site matches",
                                               iconPath: nil, symbol: "link", keepsOpen: true) {}])
            }
            return PanelResults(count: shown.count) { i in
                let (v, e) = shown[i]
                let name = !e.title.isEmpty ? e.title : e.username
                let when = dates.localizedString(for: Date(timeIntervalSince1970: Double(v.last) / 1000), relativeTo: Date())
                let title = PasswordList.siteTitle(v.url)
                return PanelItem(title: title, iconPath: nil, symbol: "link", kind: ItemKind(label: "\(name) · \(when)", standalone: true),
                                 restoresFocus: false) {
                    if let url = URL(string: v.url) { NSWorkspace.shared.open(url) }
                }
            }
        } onClose: { [unowned self] in
            host.root("")
        }, "")
    }

    // MARK: Sync

    private var server: SyncServer?
    private var serverAddress = ""
    private let allowed = AllowList()
    private var timer: Task<Void, Never>?
    private var syncing = false
    private var lastSync: Date?
    /// What the last sync did with each device.
    private var results: [(device: Tailnet.Device, outcome: String, ok: Bool)] = []
    private var syncProblem: String?

    private func startSyncing() {
        timer?.cancel()
        guard syncs else { return }
        let every = interval
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.sync()
                guard every > 0 else { return }
                try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
            }
        }
    }

    /// Syncs with every device of yours that is on, and keeps the listener for their syncs running.
    private func sync() {
        guard syncs, let vault, !syncing else { return }
        syncing = true
        host.refresh(Self.statusName)
        let port = port
        Task {
            defer {
                syncing = false
                lastSync = Date()
                host.refresh(Self.statusName)
            }
            guard let status = await Task.detached(priority: .utility, operation: { Tailnet.status() }).value else {
                syncProblem = "Tailscale is not running, so the vault does not sync"
                return
            }
            syncProblem = nil
            allowed.set(Set(status.peers.map(\.address)))
            await listen(vault, on: status.address)
            let done = await withTaskGroup(of: (Tailnet.Device, String, Bool, Int).self) { group in
                for d in status.peers where d.online {
                    group.addTask {
                        do {
                            let n = try await SyncClient.sync(vault, host: d.address, port: port)
                            return (d, n == 0 ? "In sync" : "\(n) changed here", true, n)
                        } catch {
                            return (d, "\(error)", false, 0)
                        }
                    }
                }
                var all: [(Tailnet.Device, String, Bool, Int)] = []
                for await r in group { all.append(r) }
                return all
            }
            guard self.vault === vault else { return }
            results = (done.map { ($0.0, $0.1, $0.2) } + status.peers.filter { !$0.online }.map { ($0, "Offline", false) })
                .sorted { ($0.2 ? 0 : 1, $0.0.name) < ($1.2 ? 0 : 1, $1.0.name) }
            if done.contains(where: { $0.3 > 0 }) { reload() }
        }
    }

    /// Listens on this device's tailnet address only, and only for your own devices.
    private func listen(_ vault: Vault, on address: String) async {
        if server != nil, serverAddress == address { return }
        server?.stop()
        server = nil
        do {
            let allowed = allowed
            let s = try SyncServer(vault: vault, address: address, port: port, allow: { allowed.contains($0) }) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
            try await s.start()
            guard self.vault === vault else { s.stop(); return }
            server = s
            serverAddress = address
        } catch {
            NSLog("raymarch: passwords: \(error)")
        }
    }

    private func showSync() {
        guard unlockSaved() else { ready { [unowned self] in showSync() }; return }
        guard syncs else { show([Row(title: "Sync is off (extensions.passwords.sync)", symbol: "xmark.octagon")]); return }
        results = []
        sync()
        host.show(PanelMode(name: Self.statusName, placeholder: "passwords sync") { [unowned self] _ in
            if let syncProblem { return PanelResults([PanelItem(title: syncProblem, iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {}]) }
            if syncing && results.isEmpty {
                return PanelResults([PanelItem(title: "Syncing…", iconPath: nil, keepsOpen: true, busy: true) {}])
            }
            if results.isEmpty {
                return PanelResults([PanelItem(title: "No other device of yours is in the tailnet", iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {}])
            }
            return PanelResults(results.map { r in
                PanelItem(title: r.device.name, iconPath: nil, symbol: r.ok ? "checkmark.circle" : r.device.online ? "xmark.circle" : "moon.zzz",
                          kind: ItemKind(label: r.outcome, standalone: true), keepsOpen: true) { [unowned self] in sync() }
            })
        } onClose: { [unowned self] in
            host.root("")
        }, "")
    }

    // MARK: Messages

    private struct Row {
        var title: String
        var symbol: String? = nil
        var label = ""
        var busy = false
        var action: (() -> Void)? = nil
    }

    /// Shows what went wrong and the ways on from it, so an error is not the end. Enter on the problem
    /// tries the same again, when that can help.
    private func failed(_ problem: String, more: [Row] = [], retry: (() -> Void)? = nil) {
        show([Row(title: problem, symbol: "xmark.octagon", label: retry == nil ? "" : "Try again", action: retry)] + more)
    }

    /// Shows rows that say what happened; Enter on one with an action runs it.
    private func show(_ rows: [Row], placeholder: String = "passwords") {
        host.show(PanelMode(name: Self.statusName, placeholder: placeholder) { _ in
            PanelResults(rows.map { r in
                PanelItem(title: r.title, iconPath: nil, symbol: r.symbol,
                          kind: r.label.isEmpty ? nil : ItemKind(label: r.label, standalone: true), keepsOpen: true, busy: r.busy) { r.action?() }
            })
        } onClose: { [unowned self] in
            host.root("")
        }, "")
    }
}

/// The open vault, read from the browser extension's threads.
private final class VaultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var vault: Vault?
    func set(_ new: Vault?) { lock.withLock { vault = new } }
    func get() -> Vault? { lock.withLock { vault } }
}

/// The browser extension's keys and look, read from its threads.
private final class SettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var settings = BrowserSettings()
    func set(_ new: BrowserSettings) { lock.withLock { settings = new } }
    func get() -> BrowserSettings { lock.withLock { settings } }
}

/// The tailnet addresses that may sync, read from the listener's thread.
private final class AllowList: @unchecked Sendable {
    private let lock = NSLock()
    private var addresses: Set<String> = []
    func set(_ new: Set<String>) { lock.withLock { addresses = new } }
    func contains(_ address: String) -> Bool { lock.withLock { addresses.contains(address) } }
}
