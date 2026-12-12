import Foundation

extension ScriptCommand {
    /// Read only executable, annotated scripts directly inside the selected directory.
    public static func discoverRaycastScripts(in directory: URL) -> [String: ScriptCommand] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        var scripts: [String: ScriptCommand] = [:]
        for file in files {
            guard fm.isExecutableFile(atPath: file.path),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 32 * 1024), data.starts(with: [35, 33]) else { continue }
            var tags: [String: String] = [:]
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let parts = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
                guard parts.count == 3, ["#", "//", "--"].contains(parts[0]), parts[1].hasPrefix("@raycast.") else { continue }
                tags[String(parts[1].dropFirst(9))] = parts[2].trimmingCharacters(in: .whitespaces)
            }
            guard tags["schemaVersion"] == "1", let name = tags["title"], !name.isEmpty,
                  tags["disabled"] != "true", tags["argument2"] == nil, tags["argument3"] == nil else { continue }
            let output: Output
            switch tags["mode"] {
            case "silent": output = .silent
            case "compact", "fullOutput", "inline": output = .show
            default: continue
            }
            var argument: String?
            if let raw = tags["argument1"] {
                guard let spec = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      spec["type"] as? String == "text" else { continue }
                argument = spec["placeholder"] as? String ?? "Argument"
            }
            var command = ScriptCommand(name: name, run: argument == nil ? "exec \"$RAYMARCH_SCRIPT_PATH\"" :
                "exec \"$RAYMARCH_SCRIPT_PATH\" {query}", symbol: nil, argument: argument, output: output,
                cwd: directory.path, timeout: 30, confirm: false)
            command.executablePath = file.path
            scripts["raycast-" + file.lastPathComponent] = command
        }
        return scripts
    }
}
