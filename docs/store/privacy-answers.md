# App Privacy answers for Shelfmark

Source of truth for the App Privacy section in App Store Connect. Every answer
below is a plain No, because the app keeps all data on the Mac.

## What the app does with data

- The catalog (database plus previews) is local only. It stays in the catalog folder
  on the user's disk.
- The app makes no request to any server operated by the developer. There is no
  account, no sign-in, no analytics, no telemetry, and no crash reporter.
- There are no third-party analytics, advertising, or tracking SDKs. The package has
  one open-source dependency, GRDB (SQLite), which is compiled into the app and
  collects nothing. It talks to no network endpoint.
- The app reads only the folders the user grants it with the system folder picker.
  It never writes into a source. Files named during indexing stay on the disk.
- Network sources: the app can reach SMB shares and removable drives that the user
  adds. Those connections go from the Mac to the user's own storage. Nothing is
  sent to any other party.

## App Store Connect inputs

- Data types collected: none. Do not declare any data type in any category
  (contact info, identifiers, usage data, diagnostics, or otherwise).
- Data used to track the user across apps or websites: none.
- Data linked to the user's identity: none.
- Data not linked to the user's identity: none.
- "Does this app collect data from any third-party SDKs that have their own privacy
  policy?": no.
- Privacy policy URL: the GitHub repository's public page
  (https://github.com/arozwalak/Shelfmark). The store policy is: no data beyond the
  app's own catalog leaves the device, so the developer has nothing to process.
