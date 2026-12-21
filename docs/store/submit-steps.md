# Shelfmark App Store submission runbook

This is the manual checklist for the App Store submission. Steps 1 to 3 are one-time
setup. The rest repeats for every release. Nothing in this file holds a secret: key
files live in `~/.appstoreconnect/private_keys/`, named by ID only.

## 1. Enroll and set up signing

1. Join the Apple Developer Program at developer.apple.com, if not done yet.
2. Open Xcode, Settings, Accounts. Select the account, then Manage Certificates,
   then + and pick Apple Distribution. The store upload needs this certificate to
   sign the app; Apple Development alone is not accepted by the upload.
3. Also make sure a Mac Installer Distribution certificate exists (Xcode creates it
   under Manage Certificates when asked, or create it in the developer portal).
   The `productbuild` step needs it to sign the installer package.
4. Create an App Store Connect API key with App Manager rights:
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
4. Create a Mac App Store provisioning profile:
   - developer.apple.com, Account page → Certificates, IDs and Profiles → Profiles, +, and pick
     the profile type Mac App Store.
   - App ID: dev.shelfmark.app. Distribution certificate: the Apple Distribution
     certificate from step 1 of section 1.
   - Generate, download the `.provisionprofile` file, and keep it out of the
     repository. The archive embeds it at `Contents/embedded.provisionprofile`
     (step 3 of section 5).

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
2. Build and sign the app:
   `Scripts/build-app.sh --appstore`
   Check the three sandbox entitlements:
   `codesign -d --entitlements :- build/Shelfmark.app`
   Read the script's output line. It names the signing identity. The store path
   needs "Apple Distribution". Stop and fix the certificate when the line says
   anything else, such as "ad hoc".
3. Embed the provisioning profile inside the bundle, and set its mode to 644.
   The embed must happen BEFORE the signing step: a file added to the bundle
   after `codesign` breaks the resource seal, and the upload validator answers
   with ITMS-90296 "App sandbox not enabled":
   ```
   cp <path>/Shelfmark_MAS.provisionprofile \
      build/Shelfmark.app/Contents/embedded.provisionprofile
   chmod 644 build/Shelfmark.app/Contents/embedded.provisionprofile
   ```
4. Package the app as the installer package. App Store delivery is a signed .pkg,
   not a zip of the .app:
   ```
   xcrun productbuild \
     --sign "3rd Party Mac Developer Installer: <name> (<team>)" \
     build/Shelfmark.app Shelfmark.pkg
   ```
   The sign name is the Mac Installer Distribution certificate exactly as
   `security find-identity -v -p codesigning` lists it. Add `--product
   <plist>` only to override installer metadata; the plain form is enough here.
5. Validate, then upload the package (key ID and issuer ID from step 1):
   ```
   xcrun altool --validate-app -f Shelfmark.pkg -t macos \
     --apiKey <KEYID> --apiIssuer <ISSUERID>
   xcrun altool --upload-app -f Shelfmark.pkg -t macos \
     --apiKey <KEYID> --apiIssuer <ISSUERID>
   ```
6. Fallback uploaders:
   - Transporter.app (Mac App Store): drag the validated `Shelfmark.pkg` in and
     press Deliver. Use it when altool fights the API key, not to skip validation.
   - Xcode Organizer, where an Xcode project exists; otherwise use the
     productbuild step above.
7. Wait for the processing email, then pick the build in the record's Build section.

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
