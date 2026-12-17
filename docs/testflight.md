# TestFlight

Shpindle ships through TestFlight under one signing setup, set in `project.yml`:

| Setting   | Value                     |
|-----------|---------------------------|
| Team      | `W4Y247UA65`              |
| Bundle ID | `com.elialbert.shpindle`  |

To build for another team, pass `DEVELOPMENT_TEAM=...` (and
`PRODUCT_BUNDLE_IDENTIFIER=...`) to `xcodebuild`.

## One-time setup

1. **Xcode account.** Xcode > Settings > Accounts: sign in with an Apple ID that
   is Admin on the team.
2. **Register a device.** Connect an iPhone, open `Shpindle.xcodeproj`, select it
   and press Run once. Automatic signing needs a registered device before it can
   create the development profile that `archive` uses.
3. **App record.** App Store Connect > Apps > + > New App: platform iOS, bundle
   ID `com.elialbert.shpindle`, any unused SKU. The store name must be unique
   across the App Store; the name on the home screen stays "Shpindle".
4. **Testers.** In the app's TestFlight tab, create an internal group and add the
   testers. Internal testers must first be users of the App Store Connect team.
   Internal builds need no beta review.
5. **API key (optional).** App Store Connect > Users and Access > Integrations >
   App Store Connect API. Create a key with the Admin role (needed to create the
   distribution certificate). The `.p8` downloads once; keep it outside the
   repo, e.g. `~/.appstoreconnect/private_keys/AuthKey_<ID>.p8`. Without a key
   the script uses the account signed in to Xcode.

## Each release

```sh
export ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXXX.p8   # optional
export ASC_KEY_ID=XXXX                                                # optional
export ASC_ISSUER_ID=...                                              # optional
scripts/testflight.sh --upload
```

Without `--upload` it stops after writing the signed `.ipa` to
`build/testflight/export/`. The build number is a UTC timestamp; the version is
`MARKETING_VERSION`'s MAJOR.MINOR from `project.yml` plus the merges since it
last changed (as phone deploys). TestFlight builds expire after 90 days.

## First run on a tester's phone

Open Shpindle, go to Settings > Shpindex Account, and enter the server URL
(`https://...`), username and password. No server is built into the app.
