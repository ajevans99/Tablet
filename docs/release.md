# Releases

Tablet for Mac is a zip on [GitHub Releases](https://github.com/ajevans99/Tablet/releases), signed
with Developer ID and notarized by Apple, and a Homebrew cask in
[ajevans99/homebrew-tap](https://github.com/ajevans99/homebrew-tap). The App Store versions, for
every platform, are separate; see [app-store.md](app-store.md).

## Release a version

1. On `main`, set `MARKETING_VERSION` in `Config/Project.xcconfig`. In `CHANGELOG.md`, date the
   version's heading (`## [1.0.0] - 2027-01-15`) and check its link at the bottom. That section
   becomes the release notes. Commit and push.
2. Build it on your Mac and put it in a draft release. This takes about four minutes:

   ```sh
   export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
   Scripts/release/mac.sh --draft
   ```

3. Open the draft it links to, try the app, and choose **Publish release**. That tags the commit.

Homebrew needs nothing else. Every hour, the tap looks for new releases, checks that the app installs
on a clean Mac, and updates the cask. To do it right away:

```sh
gh workflow run update.yml -R ajevans99/homebrew-tap
```

If you find a problem in a draft, fix it, push, and run the script again; it replaces the draft. Once
a release is published, people may have it, so raise the version instead.

## Set up once

Releases are built on a Mac rather than in CI, so GitHub holds no certificate or key. You need:

- **A release version of Xcode**, such as 27.1. The scripts refuse a beta.
- **The team's account** in **Xcode > Settings > Apple Accounts**. Xcode notarizes with it.
- **A Developer ID Application certificate** in your keychain. To make one, select the team there and
  choose **Manage Certificates… > + > Developer ID Application**. Only the Account Holder can, and
  it lasts five years.
- **[GitHub CLI](https://cli.github.com)**, signed in, for `--draft`.

With certificates for several teams, pass `--team`. If you publish a fork, change the app ID in
`Tablet/App/Analytics.swift` too, because these builds send usage data
([0019](decisions/0019-usage-data.md)).

## What the scripts do

| In [`Scripts/release`](../Scripts/release) | Does |
|---|---|
| `mac.sh` | Everything below, then has Apple notarize the app and zips it with its debug symbols |
| `archive.sh` | Archives the app and exports it signed with Developer ID. It overrides the signing settings in `Config/Local.xcconfig`, but not others, such as a bundle ID |
| `verify-signature.sh` | Checks the app and its extensions: the signer, timestamp, hardened runtime, App Sandbox, and version, and that they aren't development builds. With `--notarized`, it also checks Apple's ticket and asks Gatekeeper |
| `release-notes.sh` | Prints the version's section of `CHANGELOG.md` |

Without `--draft`, `mac.sh` only makes the files, in `.build/release/dist`. The build number is the
number of commits, so "1.0.0 (95)" in a bug report says which commit it's from.

## Check a download

```sh
spctl --assess --type execute --verbose=2 /Applications/Tablet.app
# /Applications/Tablet.app: accepted
# source=Notarized Developer ID
```

From a checkout, `Scripts/release/verify-signature.sh --notarized --team VSK4YJB7D8
/Applications/Tablet.app` checks everything a release does.

## Troubleshooting

**"No valid Developer ID Application identity in your keychains."** The certificate is missing, or it
expired or was revoked. `security find-identity -v -p codesigning` lists what's usable.

**The upload fails.** Open **Xcode > Settings > Apple Accounts** and check that the account doesn't
need you to sign in. The team may also have an agreement to accept on
[Apple's developer website](https://developer.apple.com/account).

**"Apple hasn't notarized the app."** Most apps take a few minutes, and the script waits 30. Check
[Apple's system status](https://developer.apple.com/system-status/). If Apple refused the app, the
message from Xcode says where its log is. `verify-signature.sh` checks for the usual reasons before
uploading. If a new dependency adds a program, the export has to sign that too.

**Homebrew still has the old version.** Look at the latest run in the
[tap's Actions](https://github.com/ajevans99/homebrew-tap/actions/workflows/update.yml). It leaves the
cask alone when the app fails a check.
