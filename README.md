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
ad hoc, and macOS then forgets the Full Disk Access permission of the app after every
build.

Run the tests with:

```
swift test
```

## Full Disk Access

Scanning a whole disk needs the permission to read files outside the home folder. Give
the app Full Disk Access once:

1. Open System Settings, then Privacy & Security, then Full Disk Access.
2. Add `build/Shelfmark.app`.

A scan without Full Disk Access finds fewer files, and the app does not warn.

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

## Source files

The app never writes to the files of a source. A source keeps its own folder, and the
catalog only reads from it.
