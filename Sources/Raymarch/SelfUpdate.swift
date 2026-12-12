import AppKit
import RaymarchCore

/// raymarch:self_update: has Homebrew fetch its taps, then upgrade raymarch-transcribe and Raymarch, and
/// restarts Raymarch if one of them changed. A shell script does it in the background and writes to
/// `log`, so the launcher stays usable; it is not ended when Raymarch quits for the upgrade.
@MainActor
final class SelfUpdate {
    private(set) var state: SelfUpdateLog.State?
    /// Called on the main thread whenever the state changes.
    var onChange: () -> Void = {}
    private var timer: Timer?

    static let log = BusyMarker.url.deletingLastPathComponent().appendingPathComponent("self-update.log")

    private static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// $1 brew, $2 the app bundle ("" when Spotter does not run from one), $3 Spotter's process ID,
    /// $4 the busy marker. It waits while Raymarch records or transcribes, as scripts/install.sh does.
    private static let script = #"""
    trap '' HUP PIPE
    BREW=$1 APP=$2 PID=$3 BUSY=$4
    export NONINTERACTIVE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_COLOR=1
    say() { echo "raymarch-update: $*"; }
    fail() { say "failed: $*"; exit 1; }
    versions() { "$BREW" list --versions raymarch-transcribe 2>/dev/null; "$BREW" list --cask --versions spotter 2>/dev/null; }
    idle() {
      waited=0
      while [ -f "$BUSY" ] && kill -0 "$(cat "$BUSY" 2>/dev/null || echo 0)" 2>/dev/null && [ "$waited" -lt 1800 ]; do
        [ "$waited" -eq 0 ] && say "Waiting for the recording to finish"
        sleep 1; waited=$((waited + 1))
      done
    }
    say "Fetching from Homebrew"
    "$BREW" update || fail "brew update failed"
    before=$(versions)
    if "$BREW" list --versions raymarch-transcribe >/dev/null 2>&1; then
      say "Upgrading raymarch-transcribe"
      "$BREW" upgrade --formula raymarch-transcribe || fail "raymarch-transcribe did not upgrade"
    fi
    cask=no
    if "$BREW" list --cask --versions spotter >/dev/null 2>&1; then
      cask=yes
      if [ -n "$("$BREW" outdated --cask spotter 2>/dev/null)" ]; then
        idle
        say "Upgrading Spotter"
        "$BREW" upgrade --cask spotter || fail "Spotter did not upgrade"
      fi
    fi
    if [ "$before" = "$(versions)" ]; then
      [ "$cask" = yes ] && say "done: Spotter is up to date" || say "done: Up to date; Spotter itself is not installed with Homebrew"
      exit 0
    fi
    idle
    say "Restarting Spotter"
    if kill -0 "$PID" 2>/dev/null; then
      kill "$PID"
      for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
    fi
    if [ -n "$APP" ] && ! pgrep -f "$APP/Contents/MacOS/" >/dev/null; then open -g "$APP"; fi
    say "done: Spotter is updated"
    """#

    func start() {
        if case .running = state { return }
        guard let brew = Self.brewPath else { return set(.failed("Homebrew not found in /opt/homebrew/bin or /usr/local/bin")) }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: Self.log.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: Self.log) else { return set(.failed("Couldn't write \(Self.log.path)")) }
        let bundle = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Self.script, "sh", brew, bundle.hasSuffix(".app") ? bundle : "",
                       String(ProcessInfo.processInfo.processIdentifier), BusyMarker.url.path]
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { p in
            let code = p.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(code) } }
        }
        do { try p.run() } catch { return set(.failed("Couldn't start the update: \(error.localizedDescription)")) }
        set(.running("Starting"))
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { self.poll() }
        }
    }

    private var logged: SelfUpdateLog.State? {
        (try? String(contentsOf: Self.log, encoding: .utf8)).flatMap(SelfUpdateLog.state)
    }

    private func poll() {
        if let s = logged, case .running = s, s != state { set(s) }
    }

    private func finish(_ code: Int32) {
        timer?.invalidate()
        timer = nil
        switch logged {
        case .done(let s)?: set(.done(s))
        case .failed(let s)?: set(.failed(s))
        default: set(.failed("The update ended with status \(code)"))
        }
    }

    /// Forgets a finished update, e.g. when the launcher closes.
    func clearFinished() {
        if case .running = state { return }
        state = nil
    }

    private func set(_ s: SelfUpdateLog.State) {
        state = s
        onChange()
    }
}
