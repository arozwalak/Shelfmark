# Shelfmark

Shelfmark is a native macOS app that catalogs disks and folders. Add a source, scan it
once, and browse, search, and find duplicates while the disk is offline. The app writes
the catalog in a local SQLite database, and it makes previews of the images and the PDFs
that it finds.

## Requirements

- macOS 26 or newer.
- Swift 6.2 with the macOS SDK (Xcode command line tools).
- The package builds with SwiftPM. It has one dependency, [GRDB](https://github.com/groue/GRDB.swift).

## Build and run

```
swift build -c release
Scripts/build-app.sh
open build/Shelfmark.app
```

`Scripts/build-app.sh` builds the app bundle `build/Shelfmark.app` and signs it. The
script signs with the Apple Development identity when one exists. Otherwise it signs
ad hoc, and macOS then forgets the saved access grants of the app after every build.

Run the tests with:

```
swift test
```

## Permissions

Shelfmark is sandboxed. It needs no Full Disk Access. The app reads only the folders
that the user picks, and it keeps the grants in saved security-scoped bookmarks:

- The first launch adopts the catalog with one pick of its folder. See **First launch
  and the sandbox** below.
- Each source is granted when you add it. The pick of the source folder saves a
  bookmark, and the app reopens the grant at every launch.
- The move of the catalog saves the bookmark of the new folder, so the next launch
  reopens it without a new pick.

The app offers the Reconnect pick when it loses the access to a source. A disk that
the user unplugged is only offline, and no pick runs for it while it is unplugged.

## First launch and the sandbox

The app is sandboxed. On the first launch it shows one choice: **Open an Existing
Catalog…** points the app at a folder that holds a catalog, and the app keeps using
that catalog in place — the app saves a security-scoped bookmark for the folder, so
later launches reopen it without asking again. **Start fresh** makes a new catalog in
the app's own container folder. If a stored catalog cannot reopen, the app shows the
cause and a Retry button that returns to the same choice.

## Data location

The catalog holds one database file and one preview folder:

```
~/Library/Application Support/Shelfmark/catalog.sqlite
~/Library/Application Support/Shelfmark/previews/
```

### Move the catalog

Open Settings and use Move Catalog… to give the catalog a different folder. The move
needs an empty folder on a local volume. Shelfmark copies the database and the previews,
checks the copy file by file, removes the old files, and quits. Open the app again; it
uses the new location. A move is not possible while a scan or a removal runs.

### Export the database

Open Settings and use Export Database… to write a snapshot of the database to a file.
The snapshot holds the live data at the moment of the export. A reader needs only the
database file and the preview folder, and it can read them while Shelfmark runs.

## Rescans

A rescan replaces the data of a source only when it finishes. A subfolder that the
rescan cannot read keeps the rows of the last readable scan of that subtree: a
permission lapse is not a deletion. The scan report still lists the unreadable paths.
A folder that the rescan does not visit at all is a deletion, and its rows go away.

The exclude editor takes one rule per line, and a rule with `*` or `?` is a wildcard.
The Skip Hidden Items toggle in Settings or the excludes sheet drops leading-dot
items with their subtrees.

## Source files

The app never writes to the files of a source. A source keeps its own folder, and the
catalog only reads from it.

## License

MIT. See LICENSE.

## Themes

Shelfmark ships in Blueprint Dark by default. Settings → Theme switches to the
light "paper blueprint" look; the choice applies live and persists. Both panels
resize from their edges (double-click resets), and the tree scroll thumb follows
your scroll.
