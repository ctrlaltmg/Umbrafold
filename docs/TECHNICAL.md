# How it works

```mermaid
flowchart LR
    A[A file is saved] --> B[FolderWatcher] --> C[SyncEngine<br>waits 0.4 s] --> D[ChangePlanner<br>fewest folders] --> E[Worker<br>in its sandbox] --> F[(Copy)]
```

| File in `Sources/UmbrafoldCore` | Does |
|---|---|
| `SyncEngine` | Decides when to sync one pair, and what to do with the result |
| `FolderWatcher` | Reports changes, using FSEvents |
| `ChangePlanner` | Turns changes into the fewest folders that cover them |
| `ExcludeRules` | Decides what's skipped |
| `PairValidator` | Refuses unsafe folders |
| `WorkerProcess`, `Worker` | Start the worker, and lock it into its sandbox |
| `SyncJob` | What the app asks of the worker, and what it reports back |
| `Mirror` | Compares the folders, copies and deletes |
| `FileCopier`, `Folder` | Copy single files, and reach them without following links |

The app is in `Sources/Umbrafold`.

## When it syncs

- 0.4 seconds after the last change, so the several writes of one save become one sync. If changes never stop, after 3 seconds.
- Completely at the start, every 10 minutes, after sleep, when a disk appears, and when macOS lost track of changes.
- After a failure: in 3, 10, 30 and 60 seconds, then every 5 minutes.

## What a sync does

1. The app checks that the folders are safe, and passes the worker a job as JSON.
2. The worker locks itself in and makes sure that no other sync uses this copy.
3. Up to eight threads compare folders and copy what's different.
4. The worker counts what's to be deleted. If that's too much, it deletes nothing and reports the number.
5. Otherwise it moves those items to `Umbrafold Archive/<date>` in the copy, or deletes them if you turned that off.
6. It removes archives older than 30 days and reports back.

A file is up to date if its size and exact date match. If the dates differ by less than two seconds, or the file was touched, its contents are compared. Disks that round dates, such as exFAT, are only read again for files that were touched. A copy that's only in the cloud is never downloaded to compare it.

On the same APFS disk, which includes most cloud drives, a copy shares its storage with the original until one of them changes. It's instant and takes no extra space.

## Speed

Apple M4, 16 GB, macOS 27.2, with `swift run -c release umbrafold-bench`. Files of 4 KB, on the internal disk:

| Files | First copy | Nothing changed | One folder changed |
|---:|---:|---:|---:|
| 1,000 | 0.22 s | 10 ms | 8 ms |
| 10,000 | 0.54 s | 32 ms | 8 ms |
| 100,000 | 5.7 s | 249 ms | 8 ms |

| From change to copy, among 10,000 files | Median | Slowest of 15 |
|---|---:|---:|
| New file | 437 ms | 482 ms |
| Edit of the same size | 437 ms | 439 ms |
| Deletion | 436 ms | 438 ms |
| 5,000 new files at once | 1.28 s | |

A file of 1 GB takes 10 ms on the same disk. To another APFS disk (a disk image) it took 0.45 s, and rsync 3.5.2 took 0.95 s. For 10,000 small files that was 5.1 s and 6.5 s.
