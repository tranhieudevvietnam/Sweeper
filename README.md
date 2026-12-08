# Sweeper

A small SwiftUI window for the [Mole](https://github.com/tw93/mole) CLI (`mo`). It runs Mole's commands, from your installed `mo` or the copy shipped inside the shared app, and shows their results. It does not clean anything on its own: every change on disk is made by `mo`, so Mole's safety checks, whitelist and operation log apply exactly as in Terminal.

Unofficial, and not affiliated with the Mole project; it is named Sweeper because Mole's [trademark policy](https://github.com/tw93/Mole/blob/main/TRADEMARK.md) reserves the Mole name. The maintainer's own native app is [Mole for Mac](https://mole.fit/).

## Screens

| Screen | Runs | What you get |
|---|---|---|
| Status | `mo status --watch --interval 2s` while Live is on (`--json` every 3 s with a Mole that has no `--watch`) | The cards `mo status` shows in Terminal: CPU with E-core and P-core load and GPU, memory with free, swap and cache, every disk with I/O, power with charger input, thermal with the hottest core and fans, ports, network with tunnel and history, top processes, swapped-out apps and high-CPU alerts |
| Clean | `mo clean --dry-run`, then `mo clean` | A report per section, the amount it can free and the full list of paths; Clean asks for confirmation first |
| Optimize | `mo optimize --dry-run`, then `mo optimize` | What each maintenance task would do, then the real run |
| Analyze | `mo analyze --json [path]` | Machine overview or any folder, sorted by size; double-click to look inside, Reveal in Finder. Read-only |
| History | `mo history --json` | Past sessions and every removed path |
| Apps | `mo uninstall --list`, `mo uninstall --dry-run <apps>` | Every app with its size and source, least used first; pick apps to see each file Mole would move to the Trash, what it only lists for review and the personal data it keeps. The uninstall itself opens in Terminal, where Mole asks first |
| Projects | `mo purge --dry-run`, then `mo purge --yes` | Build and dependency folders (`node_modules`, `target`, `.venv`…) in projects you have not worked on lately; Remove All asks for confirmation first and skips iCloud-synced folders. **Folders…** sets where Mole looks for projects (`~/.config/mole/purge_paths`, the list `mo purge --paths` edits and `mo clean` also reads); picking single folders to remove opens in Terminal |
| Installers | `mo installer --dry-run` | Disk images, packages and zipped installers you can delete, up to 50 of them; choosing and removing them opens in Terminal |
| Slim Apps | `mo slim --dry-run` | Apps that still carry Intel code and how much removing it saves; slimming opens in Terminal |
| External Drives | `mo clean --external <drive> --dry-run`, then without `--dry-run` | `.DS_Store`, `._` and `.TemporaryItems` files on a USB or Thunderbolt drive; Clean Drive asks for confirmation first |

Settings also shows whether Touch ID works for `sudo` (`mo touchid status`) and turns it on or off in Terminal.

The **Mole** menu and each screen's **Terminal** button open Terminal for the interactive parts: full clean with system caches, whitelist editors, `mo uninstall`, `mo purge` and `mo update`.

## Menu bar

Sweeper > Settings (⌘,) > **Show in menu bar** puts CPU and memory use in the menu bar, stacked like a system monitor. Clicking it opens a summary: health, CPU with temperature, memory, free disk space, battery with charger watts, network and the top three processes, with Open Sweeper, Settings and Quit. It is off by default.

While it is on, the item and the Status pane share one `mo status --watch` stream, and Sweeper keeps running after its window closes: the Dock icon goes away until the window is opened again (Open Sweeper, or opening the app from Finder or Spotlight). Pausing Live freezes the Status pane only; the menu bar keeps updating. Turning the setting off, or Command-dragging the item out of the menu bar, removes it and closing the window quits Sweeper again.

## Updates

Sweeper > **Check for Updates…** asks GitHub for the newest release of this repository (`GET /repos/<owner>/<repo>/releases/latest`, which skips drafts and pre-releases). Settings > **Updates** turns the automatic check on or off (on by default) and shows the version and when it last checked. The automatic check runs once a day while Sweeper is open and says nothing unless it finds a version you have not skipped; the menu bar summary and the sidebar then show *Sweeper x.y.z is available*.

The update window shows the release notes, with **Skip This Version**, **Later** and **Install and Relaunch**. Installing:

1. downloads `Sweeper-<version>.dmg` from the release and checks its size and SHA-256 against what GitHub reports for the file; a release asset without a checksum is not installed;
2. mounts the image read-only and out of sight, and checks the Sweeper in it: this app's bundle identifier, the release's version, newer than the running copy, and a code signature that is intact for every architecture and nested tool (when the running copy is signed with a Developer ID, the new one must be signed by the same team);
3. copies it next to the running app and swaps the two in one atomic rename, so there is never a moment without a Sweeper.app;
4. quits, opens the new copy, which removes the old one when it starts.

Nothing on disk changes until every check has passed, and a failed check says which one failed. Install waits while `mo clean` or `mo optimize` is running. A copy that cannot replace itself (a folder you cannot write to, or one macOS runs from a temporary read-only location) offers the release page instead.

Releases are signed ad hoc, so macOS treats each update as a new app for privacy grants: after an update it may ask again for Desktop, Documents and Downloads, or need Full Disk Access granted again. A Developer ID signature avoids that.

## How it runs mo

- mo starts without a terminal (stdin on `/dev/null`, `NO_COLOR=1`), which Mole treats as non-interactive mode.
- **Clean skips system caches** because they need admin rights; use *Full Clean with System Caches in Terminal* for those.
- **Optimize** asks for your password through mo's own macOS dialog for tasks that need admin rights. Cancel the dialog to skip them.
- **Stop** sends Ctrl-C to mo's whole process group; Mole stops after the current item and prints its summary.
- Mole empties the whole Trash by default. Keep it by ticking *Trash* in *Edit Whitelist in Terminal*.
- Some folders (Trash, Mail, Safari data) need Full Disk Access. When Sweeper starts mo, macOS checks Sweeper's access, so grant it to Sweeper in System Settings → Privacy & Security → Full Disk Access if those rows report "skipped".
- The first Clean preview makes macOS ask whether Sweeper may open Desktop, Documents and Downloads, once per folder. Granting Full Disk Access instead answers all of them at once.

The app looks for `mo` in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/bin` and your login shell's PATH; you can also pick the file by hand.

## Build

Requires macOS 14 or later and Xcode (its Swift toolchain).

```bash
./scripts/build-app.sh
open build/Sweeper.app
```

The version comes from the `VERSION` file and the build number from the commit count. The repository the app checks for updates is the `origin` remote's when it is on GitHub; `SWEEPER_UPDATE_REPO=owner/repo` names another and `SWEEPER_UPDATE_REPO=none` builds an app that does not check.

Copy `build/Sweeper.app` to `/Applications` to keep it. The script signs with the first *Apple Development* certificate in your keychain (or `SWEEPER_SIGN_IDENTITY`), so macOS keeps the folder and Full Disk Access grants across rebuilds. Without one it signs ad hoc, and macOS asks again after every rebuild. Either way the bundle is for this Mac, not for distribution.

Other commands:

```bash
xcrun swift test
```

```bash
xcrun swift scripts/make-icon.swift "$PWD" && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
```

A debug build can render every screen to PNGs without Screen Recording permission. It runs in the background without taking focus. Clean and Optimize show saved sample output, so the pass never starts `mo clean` or `mo optimize`, reads no private folders and adds nothing to Mole's history; Analyze scans `/Applications` unless `SWEEPER_SNAPSHOT_ANALYZE` names another folder:

```bash
./scripts/build-app.sh debug
open -n -W -g --env SWEEPER_SNAPSHOT_DIR=/tmp/sweeper-snaps build/Sweeper.app
```

Add `--env SWEEPER_SNAPSHOT_ONLY=status` or `=clean` to stop after the Status or Clean screens, or `=menubar` with `--args -showInMenuBar YES` to draw the menu bar label, its panel and Settings and check that closing and reopening the window works (the argument turns the item on for that launch only), `--env SWEEPER_SNAPSHOT_HEIGHT=1200` for a taller window (macOS caps it at the screen; Status is also captured scrolled to the bottom), and `--env SWEEPER_SNAPSHOT_DUMP=1` to print the window's view tree with each capture.

`=tools` draws Apps, Projects, Installers, Slim Apps and External Drives from saved output and sample drives, so it lists no real apps, scans no project or Downloads folder and needs no drive plugged in. Each capture also logs the window frame to `snapshot.log`.

`=idle` with `--args -showInMenuBar YES` measures what Sweeper costs while it lives in the menu bar: it closes the window, writes to `snapshot.log` its own CPU time over `SWEEPER_IDLE_SECONDS` (default 60), the status updates in that time and the time spent drawing the item, then reopens the window and captures it (the "Updated" time should be the newest update). mo's own time is not counted. A debug build is unoptimized; for numbers close to a release, build with `xcrun swift build -c release -Xswiftc -DDEBUG` and put that binary in a debug bundle.

`=update` draws the update window, the menu bar summary and Settings after a check, against the real release or against a saved feed named by `--env SWEEPER_UPDATE_FEED=file:///…/feed.json` (the API's JSON, with `browser_download_url` pointing at a local disk image). `--env SWEEPER_UPDATE_STATES=1` adds every state of the window, and `--env SWEEPER_UPDATE_INSTALL=1` installs what the check found: the copy is replaced, quits, and the new one opens in the background and writes its version to `snapshot.log`. Run it on throwaway copies outside Applications, built with their own identifier so they share no settings or privacy grants with your Sweeper; the update passes never look for `mo`:

```bash
SWEEPER_BUNDLE_ID=local.sweeper.Sweeper.updatetest SWEEPER_SIGN_IDENTITY=- SWEEPER_OUT_DIR=/tmp/sweeper-old ./scripts/build-app.sh debug
```

## Share

```bash
./scripts/package-dmg.sh
```

This writes `dist/Sweeper-<version>.dmg`: one app for Apple silicon and Intel Macs (macOS 14 or later) with its own copy of Mole inside, an Applications shortcut to drag it onto, *Read Me First.txt*, and a *Mole source (GPL-3.0)* folder. Your own copy in `build/` is left alone and keeps using your installed `mo`.

- **Mole inside the app.** `scripts/bundle-mole.sh` takes the commit checked out in your Mole checkout (`../Mole_Fake`, or `MOLE_SOURCE`), never uncommitted changes, and builds Mole's Go tools for both architectures with `-trimpath`, so no path from this Mac ends up in them. `MOLE_REF=V1.74.0 ./scripts/package-dmg.sh` ships a release tag instead; Go may download a missing module on the first build of a new version.
- The app runs, in order: a `mo` picked with *Choose mo…*, the copy inside the app, then an installed `mo`. The sidebar says *Included with Sweeper* for the inside copy, and *Update Mole in Terminal* is hidden for it, because `mo update` would rewrite files inside the signed app. A new Mole version means a new DMG.
- **License.** Mole is GPL-3.0, so sharing its binaries means offering its source: the DMG carries the exact source archive, `LICENSE` and `BUILD-INFO.txt`, which states when the copy is modified rather than a release.
- **Name.** Mole's `TRADEMARK.md` asks that forks and redistributions use their own name and not imply they come from the Mole project, so the app is Sweeper, its menu of Mole commands is *Tools*, and Read Me First and the About panel say it is unofficial. Text that describes what Mole itself does still names Mole.
- Without a *Developer ID Application* certificate the app is signed ad hoc and is not notarized, so macOS blocks its first launch on other Macs. They allow it once in System Settings → Privacy & Security → *Open Anyway*; the read-me in the disk image says so. Your *Apple Development* certificate does not help here, and it would put your Apple ID in the shared signature, so the script does not use it.
- With a Developer ID certificate (paid Apple Developer Program) the script signs with it and the hardened runtime. Save notary credentials once and pass the profile name to notarize, after which the app opens anywhere without a warning:

```bash
xcrun notarytool store-credentials sweeper-notary --apple-id <apple-id> --team-id <team-id>
```

```bash
SWEEPER_NOTARY_PROFILE=sweeper-notary ./scripts/package-dmg.sh
```

### Releasing an update

Installed copies update from the newest published release, so a release must look like this:

1. Raise the version in `VERSION` (for example `0.2.0`) and commit.
2. `./scripts/package-dmg.sh` writes `dist/Sweeper-0.2.0.dmg`.
3. Publish a release whose tag is `v` plus that version, with the disk image attached under the same name:

```bash
gh release create v0.2.0 dist/Sweeper-0.2.0.dmg build/mole-bundle/Mole-*-source.tar.gz --title "Sweeper 0.2.0" --notes-file notes.md
```

The tag, the version inside the app and the file name must agree, or installed copies refuse the update. GitHub records each file's SHA-256 when it is uploaded; that is the checksum the app compares. Drafts and pre-releases are never offered. The release notes are shown in the update window, Markdown included.

## Layout

```
Sources/Sweeper/
  App/      entry point, app state, debug snapshots
  CLI/      locating mo, spawning it in its own process group, parsing its report
  Models/   JSON shapes for status, analyze, history and the clean preview list
  Update/   release feed, download and install checks, update state
  Views/    one view per screen plus shared components
Tests/SweeperTests/   parser and decoder tests against real mo output shapes, update checks
VERSION   the app's version
scripts/  build-app.sh, bundle-mole.sh, package-dmg.sh, make-icon.swift
```
