# Security

Please report security problems privately through [Report a vulnerability](../../security/advisories/new), not in a public issue.

## What the app can do

Umbrafold is two programs. The **app** shows the menu bar panel, watches folders for changes and saves settings. The **worker** does all copying and deleting. It's started for each sync, and before it touches a file it locks itself into a macOS sandbox that can't be opened again:

| | Worker |
|---|---|
| Original folder | Read only |
| Copy | Read and write. Read only for a preview |
| All other files, even their names or sizes | No access |
| Network | No access |
| Starting programs, reaching other programs | No access |

The app itself isn't in Apple's App Sandbox. That sandbox marks every file an app writes as downloaded from the internet, which would stop scripts and tools in the copy from running. The worker's own sandbox is stricter, because it's limited to one pair of folders.

Both programs use the hardened runtime. There are no third-party libraries and there is no networking code, which every build checks.

## How your files are protected

- Files are reached from the two open folders and never through symbolic links. Links are copied as links.
- Deleting comes last, and only affects items that were seen before and are still missing from the original.
- Large deletions, and an original that's suddenly empty, wait for approval. Approval applies once.
- System folders, personal folders such as Documents, the top of a cloud drive or disk, and folders that overlap with another pair can't hold a copy. This is checked before every sync.
- The right to run as another user (setuid) and the address a file was downloaded from aren't copied.
- Settings and the log can only be opened by you. They stay on this Mac.

## What was tested

Before version 1.0 the code was reviewed and attacked by its author with automated help. This wasn't an audit by an independent firm. The attacks are part of `swift test`:

| Attack | Result |
|---|---|
| Reading, writing or listing anything outside the two folders from inside the worker | Refused |
| Network, starting programs, signalling the app, loosening the sandbox | Refused |
| Folder names with quotes, line breaks or sandbox rules in them | Harmless |
| Links that lead outside, also when swapped in during a sync | Never followed |
| Broken settings files, jobs and workers | Reported, nothing is changed |
| Disks that fill up or disappear during a sync | Reported, nothing is deleted |
| Line breaks in names, to fake log entries | Removed |
| Thousands of random changes | The copy always matches |

The address and thread sanitizers report no problems.

These problems were found and fixed on the way:

| Problem | Severity |
|---|---|
| Two pairs could share one destination and delete each other's files | High |
| A copy's folder could be replaced by a link to another folder after it was added | High |
| A pair refused as unsafe at launch could still start after sleep | High |
| A deletion that needed approval was carried out up to the limit before asking | Medium |
| An approval was kept after a failed sync and could apply to other files later | Medium |
| A file that changed all the time could delay syncing without end | Medium |
| The archive couldn't hold a file and a folder of the same name from one day | Low |
| Renaming only upper and lower case left the old name on some disks | Low |

## Known limits

- Other software running as you can change the settings file, and so have the app copy a folder that the app may access. macOS doesn't separate programs of the same user from each other here.
- The worker's sandbox uses a system function that Apple doesn't document, although browsers rely on it too. If it's ever missing, the worker refuses to run.
- Copies aren't encrypted by Umbrafold. They're as private as the place you choose.
