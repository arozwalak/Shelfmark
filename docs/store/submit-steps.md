# Shelfmark App Store submission runbook

This is the manual checklist for the App Store submission. Steps 1 to 3 are one-time
setup. The rest repeats for every release. Nothing in this file holds a secret: key
files live in `~/.appstoreconnect/private_keys/`, named by ID only.

## 1. Enroll and set up signing

1. Join the Apple Developer Program at developer.apple.com, if not done yet.
2. Open Xcode, Settings, Accounts. Select the account, then Manage Certificates,
   then + and pick Apple Distribution. The store upload needs this certificate;
   Apple Development alone is not accepted by the upload.
3. Create an App Store Connect API key with App Manager rights:
   App Store Connect, Users and Access, Integrations, App Store Connect API, +.
   Download the `.p8` file once and move it to
   `~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8`.
   Write down the key ID and the issuer ID. Keep both out of the repository.

## 2. Create the app record

1. In developer.apple.com, Certificates, IDs and Profiles, Identifiers: register a
   new App ID, App IDs, App. Use the explicit bundle ID `dev.shelfmark.app`.
   The build script already signs with this exact ID.
2. In App Store Connect, My Apps, +, New App:
   - Name: Shelfmark
   - Primary language: English (U.S.)
   - Bundle ID: dev.shelfmark.app
   - SKU: shelfmark-1
3. Under the app record, App Information: primary category Utilities. Leave the
   secondary category empty. Subtitle: "Disks, indexed and searchable".

## 3. Check the icon pipeline

1. The icon source is `Resources/icon-source.jpeg` (1024 x 1024). The icns is
   `Resources/Shelfmark.icns`, produced by `Scripts/make-icon.sh`. It rounds the art
   to the macOS squircle on a transparent canvas and packs all iconset sizes.
2. If the art ever changes: replace the JPEG and run `Scripts/make-icon.sh` again.
3. Verify a built bundle carries it:
   `plutil -p build/Shelfmark.app/Contents/Info.plist | grep -i icon` shows
   `CFBundleIconFile = Shelfmark`, and
   `ls build/Shelfmark.app/Contents/Resources/Shelfmark.icns` exists.

## 4. Screenshots

Take 3 screenshots at 1280 x 800 (or 2560 x 1600) from the polished UI, dark theme:

1. The main window with several sources and a populated tree.
2. The search field with a live query over an offline disk.
3. The duplicates view, or the preview panel on an image.

macOS screenshot shortcut: Cmd-Shift-5, or `screencapture` with the window. Trim the
desktop background to the exact size. Upload in the record's Screenshots section,
platform macOS.

## 5. Build and upload

1. Set the version: edit the heredoc in `Scripts/build-app.sh`. The store
   `CFBundleShortVersionString` is the marketing version (for example 1.0);
   `CFBundleVersion` is the build number, which must rise with every upload.
   The rest of the script stays as it is.
2. Build and sign:
   `Scripts/build-app.sh --appstore`
   Check the three sandbox entitlements:
   `codesign -d --entitlements :- build/Shelfmark.app`
   The script fails over to ad hoc signing when no Apple Distribution certificate
   exists, so read its output and stop if it says anything but Apple Distribution.
3. Zip the bundle:
   `ditto -c -k --keepParent build/Shelfmark.app Shelfmark.zip`
4. Validate, then upload (key ID and issuer ID from step 1):
   ```
   xcrun altool --validate-app -f Shelfmark.zip \
     --apiKey <KEYID> --apiIssuer <ISSUERID> --platform osx
   xcrun altool --upload-app -f Shelfmark.zip \
     --apiKey <KEYID> --apiIssuer <ISSUERID> --platform osx
   ```
5. Wait for the processing email, then pick the build in the record's Build section.

## 6. Metadata and privacy

1. Paste the description from `docs/store/description.md`. The keywords file is
   `docs/store/keywords.txt` (100 characters or fewer).
2. App Privacy: follow `docs/store/privacy-answers.md` (every answer is a No; no
   data collection, no third-party SDKs).
3. Support URL: the GitHub repository page. No marketing site exists.
4. Age rating: answer as listed (no content concerns; the app is a file indexer).

## 7. Review notes and submit

Review may need a demo explanation, because the sandbox catalog model is uncommon:

- "Shelfmark indexes disks and folders into a local, searchable catalog. On first
  launch it asks to point at an existing catalog or to start fresh. For review:
  pick Start fresh, then add a source with the + button and grant any folder,
  for example your Documents folder. A scan over a small folder finishes in
  seconds. Then search by any file name substring, and see previews and
  duplicates. The app cannot and does not ask for Full Disk Access; it works
  entirely inside the folders the user grants."
- Add the public GitHub repository URL as the reference for expectations.
- Submit for review.

## After approval

The app appears under all countries by default, price free. Update
`CFBundleShortVersionString` and `CFBundleVersion` in `Scripts/build-app.sh` for
every later release, and repeat section 5 to 7.
