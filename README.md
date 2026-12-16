# Headroom

[![Latest release](https://img.shields.io/github/v/release/hrvojeBencik/headroom)](https://github.com/hrvojeBencik/headroom/releases/latest) ![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple) ![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)


Headroom is a native macOS menu bar app for developers. It finds the caches, build products and tool data that pile up on your startup disk, lets you review every item, then cleans only what you checked. It can also move big folders (DerivedData, simulators, SDKs, project folders) to an external drive and leave a link behind, so your tools keep working while the disk frees up. The Apps page lists your installed apps by size, including their data, and moves an app and its `~/Library` data to the Trash. The app makes no network requests and collects no telemetry.

Headroom is free and open source under the MIT license. It is not affiliated with Apple.

## Install

With Homebrew:

```sh
brew install --cask hrvojeBencik/tap/headroom
```

To update an existing install:

```sh
brew update && brew upgrade --cask headroom
```

Or download the DMG from the [GitHub Releases](https://github.com/hrvojeBencik/headroom/releases) page and drag Headroom to Applications.

Headroom needs macOS 14 or later.

## What Headroom touches

Every cleaning rule lives in [`rules.json`](Packages/HeadroomKit/Sources/HeadroomKit/Catalog/rules.json). Nothing outside these locations is ever scanned for cleaning, and Headroom also looks for build artifacts inside the project folders you add in Settings. `~` is your home folder.

| ID | Location or command | Default action |
|---|---|---|
| `xcode.derived-data` | `~/Library/Developer/Xcode/DerivedData/*` | Delete permanently |
| `xcode.device-support` | `~/Library/Developer/Xcode/*DeviceSupport/*` | Delete permanently |
| `xcode.previews` | `~/Library/Developer/Xcode/UserData/Previews` | Delete permanently |
| `xcode.archives` | `~/Library/Developer/Xcode/Archives/*` | Move to Trash |
| `simulator.caches` | `~/Library/Developer/CoreSimulator/Caches` | Delete permanently |
| `simulator.unavailable` | `xcrun simctl delete unavailable` | Run command |
| `android.gradle-caches` | `~/.gradle/caches` | Delete permanently |
| `android.gradle-wrapper` | `~/.gradle/wrapper/dists/*` | Delete permanently |
| `android.avd` | `~/.android/avd/*.avd` | Move to Trash |
| `android.system-images` | `~/Library/Android/sdk/system-images/*` | Move to Trash |
| `packages.npm` | `~/.npm/_cacache` | Delete permanently |
| `packages.yarn` | `~/Library/Caches/Yarn` | Delete permanently |
| `packages.pnpm` | `pnpm store prune` | Run command |
| `packages.pub` | `~/.pub-cache/hosted` | Delete permanently |
| `packages.cocoapods` | `~/Library/Caches/CocoaPods` | Delete permanently |
| `packages.homebrew` | `brew cleanup --prune=all` | Run command |
| `packages.pip` | `~/Library/Caches/pip` | Delete permanently |
| `packages.cargo` | `~/.cargo/registry/cache`, `~/.cargo/registry/src` | Delete permanently |
| `packages.go` | `go clean -modcache` | Run command |
| `docker.prune` | `docker system prune -f` | Run command |
| `general.app-caches` | `~/Library/Caches/*` (except `~/Library/Caches/Yarn`, `~/Library/Caches/CocoaPods`, `~/Library/Caches/pip`, `~/Library/Caches/Homebrew`) | Delete permanently |
| `general.logs` | `~/Library/Logs/*` | Delete permanently |
| `general.trash` | `~/.Trash/*` | Delete permanently |

Folders you can relocate to an external drive (copied to `<drive>/Headroom/<id>` behind a link, except projects, which keep their folder name):

| ID | Source |
|---|---|
| `projects` | A project folder you choose |
| `xcode.derived-data` | `~/Library/Developer/Xcode/DerivedData` |
| `xcode.archives` | `~/Library/Developer/Xcode/Archives` |
| `xcode.device-support` | `~/Library/Developer/Xcode/iOS DeviceSupport` |
| `simulator.devices` | `~/Library/Developer/CoreSimulator/Devices` |
| `android.sdk` | `~/Library/Android/sdk` |
| `android.avd` | `~/.android/avd` |
| `gradle` | `~/.gradle` |
| `pub-cache` | `~/.pub-cache` |
| `npm` | `~/.npm` |
| `cocoapods` | `~/Library/Caches/CocoaPods` |

### Apps

The Apps page lists every `.app` in `/Applications` and `~/Applications` (and one folder below them, such as `/Applications/Utilities`) with the space the app and its data take. Moving an app to the Trash also offers the data it keeps in `~/Library`, each item checked by default and listed before anything moves. Data is matched by the app's exact bundle id (or, for Application Support, Caches and Logs, its exact name) in these folders: `Application Support`, `Caches`, `Preferences`, `Containers`, `Saved Application State`, `HTTPStorages`, `WebKit`, `Logs` and `Application Scripts`. Everything goes to the Trash, never deleted permanently. Apps that are part of macOS, Headroom itself and apps that are running cannot be removed.

## Safety

- Review before removal: nothing is removed unless you checked it in the review list, and quitting a tool first is required where a rule says so.
- Each item goes to the Trash or is deleted permanently, as you choose per item. Permanent deletes are confirmed in a separate sheet.
- A path guard checks every removal, copy, rename and link right before it runs. It resolves links and always refuses `/`, your home folder, `~/Library`, `~/Documents`, `~/Desktop`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music` and any `.git` folder. For a removal it also requires the real path to sit inside the rule's location.
- Command rules (Docker, Homebrew, pnpm, Go, unavailable simulators) run the tool's own cleanup command. The tool decides what goes, nothing passes through the Trash, and it cannot be undone.
- Removing an app only moves it and the data you checked to the Trash, so you can put them back from there. Only apps in `/Applications` and `~/Applications` are listed, and only data whose name exactly matches the app, directly inside its `~/Library` folder, is offered.
- Relocation uses verified copies and keeps a hidden backup of the original until you confirm the move.
- A journal records each relocation step, so after a crash or a quit mid-move the next launch rolls back or completes the half-finished step without losing data. When that needs the drive, or the state is not one it recognises, it changes nothing and asks you to reconnect the drive or check the folders it names.
- Erase asks you to type the drive's new name, re-checks right before erasing that the volume still sits on the same external disk, and refuses a drive that holds relocated folders on any of its volumes.
- Eject ejects the whole drive. It is refused while Headroom works on that drive, and names the app that keeps the drive busy.

## Adding a rule

Edit `Packages/HeadroomKit/Sources/HeadroomKit/Catalog/rules.json`, then run `make test`.

## Building from source

```sh
brew install xcodegen && make project && open Headroom.xcodeproj
```

`make test` runs the package tests and `make build` builds the app. CI runs both on every pull request.

## Contributing

### Translations

Headroom ships in English only. User-facing strings live in `App/Resources/Localizable.xcstrings`. Before adding a language, open `Headroom.xcodeproj` in Xcode and build once: Xcode fills the catalog automatically. Then add the language in the catalog editor.

## License

MIT. See [LICENSE](LICENSE).
