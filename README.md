<p align="center"><img src="docs/images/icon.png" width="128" alt=""></p>
<h1 align="center">Umbrafold</h1>
<p align="center">Keeps a copy of your folders that's always up to date. A small, private menu bar app for macOS.</p>

<p align="center">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png">
<img src="docs/images/panel-light.png" width="340" alt="The panel in the menu bar, with three folders: one up to date, one waiting for its disk and one with deletions that need approval">
</picture>
</p>

Choose a folder and where its copy goes: a cloud drive such as Proton Drive, iCloud Drive or Dropbox, an external disk or a network disk. From then on, every save, rename and deletion reaches the copy in about half a second.

## Features

- **Instant.** Only what changed is copied, about 0.4 seconds after you save.
- **Exact.** The copy mirrors the original, deletions included. You can turn that off for each folder, and then nothing is ever deleted from the copy.
- **Careful with your files**
  - Deleted files stay in an "Umbrafold Archive" folder in the copy for 30 days.
  - Deleting more than 500 items at once needs your OK. You choose the number.
  - An empty original, such as a disk that isn't ready, never empties the copy.
  - Files are copied under a temporary name and swapped in when complete.
- **Private.** No network access, no accounts, no analytics. It never needs Full Disk Access.
- **Locked in.** Copying is done by a separate program that can only read the original and write the copy. macOS enforces it.
- **Self-reliant.** It waits for missing disks, catches up after sleep, tries again after errors and checks everything every 10 minutes.
- **Light.** About 50 MB of memory, and next to no processor time when nothing changes.

## Install

Needs macOS 14 or later, on Apple silicon or Intel. Nothing else has to be installed.

1. Download the disk image from [Releases](../../releases) and open it.
2. Drag Umbrafold to the Applications folder, then open it.
3. Click **Add a Folder…**, choose the folder and then where its copy goes. A new folder is best.

macOS may ask once if Umbrafold can use the place you chose.

## Settings

<p align="center"><img src="docs/images/settings.png" width="480" alt="The settings window"></p>

Under **Skip**, you can list items that aren't copied, one per line:

| Pattern | Skips |
|---|---|
| `.DS_Store` | Everything with this name |
| `node_modules/` | Folders with this name |
| `*.log` | Names that end with .log |
| `/build` | Only the item at the top of the folder |

## Good to know

- Changes go one way, from the original to the copy. What you change in the copy is replaced.
- Deleted files are kept for 30 days, but earlier versions of edited files aren't. Many cloud drives keep those, and Time Machine does too.
- Some disks, such as exFAT, can't store permissions or Finder tags.
- Pipes, sockets and folder tags aren't copied.

## Security

[SECURITY.md](SECURITY.md) explains what the app can and can't do, what was tested, and how to report a problem. [How it works](docs/TECHNICAL.md) has the details and measurements.

## Build it yourself

Needs Xcode 27.3 or later.

```bash
./scripts/build.sh    # build/Umbrafold.app, for this Mac
swift test            # all tests, on temporary folders and disk images
```

`./scripts/release.sh` makes the signed and notarized disk image. It needs a Developer ID certificate.

## Uninstall

Turn off **Open at login**, quit Umbrafold and move it to the Trash. Your folders and their copies stay as they are. The app's own files are in two folders named after it, so uninstallers find them:

```
~/Library/Application Support/io.github.ctrlaltmg.umbrafold
~/Library/Logs/io.github.ctrlaltmg.umbrafold
```

## License

[MIT](LICENSE)
