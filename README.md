# Raymarch

## Classic launcher

![Classic launcher with sample commands](docs/screenshots/classic-launcher.png)

For this fork, clone the classic launcher branch and run it on macOS:

```sh
git clone -b classic-launcher https://github.com/henrii77/raymarch.git
cd raymarch
RAYMARCH_WITHOUT_VAULT=1 make run
```

This build includes the launcher and omits the upstream Vault password manager and its browser host. With access to the Vault repository, run `git submodule update --init Vault` and build normally. Existing settings in the `[appearance]` table override the new defaults. Remove the individual overrides you want to reset.

## Upstream Homebrew install

On an Apple silicon Mac with macOS 13 or later, run:

```sh
brew tap sylvanfranklin/raymarch
brew trust sylvanfranklin/raymarch
brew install --cask raymarch
open -a Raymarch
```

Press `⌥Space` to open the launcher. Type an app or command name and press `Return`. Use `⌘K` for actions or `⌥V` for clipboard history.

![Raymarch launcher showing apps and commands](docs/screenshots/apps.png)

## Extensions

| Extension | Commands or settings | Use |
| --- | --- | --- |
| Files | `files:search_files` (Search Files) | Search the persistent local filename index for files and folders under `[extensions.files].paths`. Return opens a result. Press ⌘O on a file to choose an application for this opening. In Actions (⌘K), choose Reveal in Finder, Copy Path (⌃⌘C), or Copy File URL. For files, Copy File (⌘C) puts a file reference on the clipboard for pasting in Finder. For folders, ⌘C copies the path. |
| Symbols | `symbols:emoji`, `symbols:unicode` | Find a character by name or code point. Press `Return` to paste or `⌘C` to copy. |
| Clipboard | `clipboard:history`, `clipboard:typewrite` | Paste an earlier copy or type the clipboard as keystrokes. |
| macOS | `macos:procs`, `macos:ports` | Find a process by CPU use or see which process owns a port. |
| Devices | `bluetooth:devices`, `wifi:join` | Connect a paired device or join a network. |
| Vault | `passwords:search`, `passwords:username`, `passwords:add` | Paste a password or username, or create a login. |
| Vault management | `passwords:import`, `passwords:audit`, `passwords:sync`, `passwords:lock` | Import logins, review weak or reused passwords, sync across your tailnet, or lock this device. |
| Browser autofill | `passwords:browser_setup`, `passwords:sites` | Set up autofill in a Chromium browser or open a saved site. |
| App removal | `[extensions.uninstall]` | Select an app and press `⌘X`. Review its files before removal. For a Homebrew cask, Raymarch also runs `brew uninstall --zap --force`. |
| Semantic search | `[extensions.semantic]`, `dictionary:reverse` | Find an app, command, or word by meaning. Both need a local embeddings server. For reverse lookup, set `reverse = true` in `[extensions.dictionary]`. |
| Transcription | `transcribe:record`, `transcribe:history`, `transcribe:models` | Dictate on device, browse past transcripts, or check model downloads. |

**Search shortcuts.** In the launcher, ⌘1 searches applications, ⌘2 searches files and folders, ⌘3 searches commands, and ⌘4 returns to all results. Switching keeps the text you have typed.

**File search.** The main launcher and Search Files share a local filename index. The first crawl runs in the background and publishes results as folders finish. Later launches can query the saved index immediately while Raymarch reconciles changes. Configure the folders and exclusions under `[extensions.files]`. Raymarch indexes names, paths and filesystem metadata.

**Browser setup.** Run `passwords:browser_setup`. Open `chrome://extensions`, enable **Developer mode**, select **Load unpacked**, and choose the folder shown in Finder. Press `⌘⇧L` to fill the last login used on a site.

**Transcription install.** Run `brew install sylvanfranklin/raymarch/raymarch-transcribe`. The first model download is about 820 MB.

## Raycast script commands

Place executable scripts directly in `~/scripts`. Raymarch reads the Raycast v1 metadata and lists each command under its `@raycast.title`. Adding, editing, renaming, or removing a script refreshes the launcher automatically. The script runs only when invoked, using its shebang and its containing directory.

Silent commands run in the background. Compact, fullOutput, and inline commands show their output after invocation. Scripts can take one text argument. Other input types and multi-argument scripts are skipped.

## Configuration

Open `raymarch:settings` or edit `$XDG_CONFIG_HOME/raymarch/config.toml`. To add a command that speaks the text you enter, add:

```toml
[scripts.say]
name = "Speak text"
run = "say -- {query}"
argument = "text to speak"
```

## Development

```sh
git clone --recurse-submodules https://github.com/SylvanFranklin/raymarch.git
cd raymarch
make run
```

| Command | Use |
| --- | --- |
| `make check` | Validate the config and print its path. |
| `make test`, `make bench` | Run tests or measure launcher performance on your Mac. |
| `make install` | Integrate the current branch into local `main`, build, install, and restart. |
| `make watch` | Reinstall after source changes. |
