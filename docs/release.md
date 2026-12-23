# Releases

Tablet for Mac ships as a disk image signed with a Developer ID certificate and notarized by
Apple, on [GitHub Releases](https://github.com/ajevans99/Tablet/releases), and as a Homebrew cask
in [ajevans99/homebrew-tap](https://github.com/ajevans99/homebrew-tap). The App Store
versions, for every platform, are built and submitted by hand; see
[docs/app-store.md](app-store.md). For the disk image, two workflows do the work:

| Workflow | Runs on | Does |
|---|---|---|
| [`release.yml`](../.github/workflows/release.yml) | a pushed tag `vX.Y.Z`, or by hand as a dry run | Archives the app, signs it with Developer ID, notarizes and staples the app and a disk image, and creates a **draft** release with the files attached |
| [`homebrew.yml`](../.github/workflows/homebrew.yml) | a release being published, or by hand with a tag | Renders the cask for that version and commits it to the tap |

Each step is a script in [`Scripts/release`](../Scripts/release), so you can run the same steps
on your Mac (see [Building locally](#building-locally)):

| Script | Does |
|---|---|
| `version.sh` | Checks the tag against `MARKETING_VERSION` in `Config/Project.xcconfig` |
| `require-secrets.sh` | Fails early, naming every missing secret |
| `import-certificate.sh` | Imports the certificate into a temporary keychain (CI only) |
| `archive.sh` | Archives with Developer ID signing and exports with `Config/ExportOptions-DeveloperID.plist`. The build sends usage data ([0019](decisions/0019-usage-data.md)), so if you publish a fork, change the app ID in `Tablet/App/Analytics.swift` |
| `verify-signature.sh` | Checks the signer, team, timestamp, hardened runtime, App Sandbox, absence of `get-task-allow`, version and, with `--notarized`, the stapled ticket and Gatekeeper; the same for each extension in the app, which must have the app's version |
| `notarize.sh` | Submits to the notary service, prints the log, and staples the ticket |
| `make-dmg.sh` | Makes and signs `Tablet-<version>.dmg` with the app and a link to `/Applications` |
| `release-notes.sh` | Prints the version's section of `CHANGELOG.md` |
| `publish.sh` | Creates or updates the draft release |
| `render-cask.sh` | Fills in [`Packaging/Homebrew/tablet.rb.template`](../Packaging/Homebrew/tablet.rb.template) |

The version comes from the repository: the tag must match `MARKETING_VERSION`, and the build
number (`CFBundleVersion`) is the Release workflow's run number, so every build has a higher one
than the last. Don't rename `release.yml`, which would restart the count.

## One-time setup

You need a paid Apple Developer Program membership and admin access to both repositories.

### Developer ID certificate

1. Create a **Developer ID Application** certificate: in Xcode, **Settings > Accounts**, select
   the team, **Manage Certificates…**, then **+ > Developer ID Application**. Only the team's
   Account Holder can create one. It lands in your login keychain with its private key.
2. In Keychain Access, under **My Certificates**, select "Developer ID Application: *name*
   (*team ID*)", choose **File > Export Items…**, save it as a `.p12` and set a strong password.
   Export it from **My Certificates** so the private key comes with it.
3. Copy it as base64, store it as a secret (below), then delete the file:

   ```sh
   base64 -i DeveloperIDApplication.p12 | pbcopy
   ```

The certificate is valid for five years. When you renew it, replace the two certificate secrets.

### App Store Connect API key

The workflow notarizes with an API key rather than your Apple Account password.

1. In [App Store Connect](https://appstoreconnect.apple.com), go to **Users and Access >
   Integrations > App Store Connect API > Team Keys** and add a key with the **Developer** role.
2. Note the **Issuer ID** above the list and the key's **Key ID**, and download
   `AuthKey_<key ID>.p8`. You can download it only once.
3. Copy it as base64 for the `ASC_KEY_P8` secret, then keep the file somewhere safe or delete it:

   ```sh
   base64 -i AuthKey_ABCDE12345.p8 | pbcopy
   ```

   The script also accepts the file's text as is, starting `-----BEGIN PRIVATE KEY-----`.

### The `release` environment

The signing secrets live in a GitHub environment, so a release needs your approval and can only
run from a release tag or `main`.

1. In the repository, **Settings > Environments > New environment**, name it `release`.
2. Tick **Required reviewers** and add yourself. If you're the only maintainer, leave **Prevent
   self-review** unticked, or you can't approve your own release.
3. Under **Deployment branches and tags**, choose **Selected branches and tags** and add two
   rules: the tag `v*` (releases) and the branch `main` (dry runs).
4. Add these **environment secrets**:

   | Secret | Value |
   |---|---|
   | `DEVELOPER_ID_CERTIFICATE_P12` | The `.p12`, base64-encoded |
   | `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Its password |
   | `APPLE_TEAM_ID` | Your 10-character team ID ([Membership details](https://developer.apple.com/account#MembershipDetailsCard)) |
   | `ASC_KEY_ID` | The API key's Key ID |
   | `ASC_ISSUER_ID` | The Issuer ID |
   | `ASC_KEY_P8` | `AuthKey_<key ID>.p8`, base64-encoded |

Also worth turning on:

- A tag ruleset (**Settings > Rules > Rulesets > New tag ruleset**) targeting `v*` that restricts
  creating, updating and deleting tags to maintainers.
- **Release immutability** (**Settings > General > Releases**), so a published release's tag and
  files can't change afterwards.

### Homebrew tap token

The Homebrew workflow pushes to `ajevans99/homebrew-tap` with a fine-grained personal access token.

1. **Settings > Developer settings > Personal access tokens > Fine-grained tokens > Generate new
   token**. Resource owner: `ajevans99`. Repository access: **Only select repositories**,
   `ajevans99/homebrew-tap`. Permissions: **Contents: Read and write**. Nothing else.
2. Create a second environment, `homebrew`, with the same deployment rules as `release` (`v*`
   tags and `main`) but no required reviewers: publishing the release is the approval. Add the
   token as its secret `HOMEBREW_TAP_TOKEN`.
3. Note the token's expiry date. When it expires, the Homebrew workflow fails until you replace it.

The tap's README only mentions Orchard; add Tablet to it when the first cask lands.

### Runner

The workflow uses GitHub's hosted `xcode-27` image with Xcode 27.3, like CI (see
[docs/ci.md](ci.md#runner)). To build releases on your own Mac, set the repository variables
`TABLET_RELEASE_RUNNER` (a runner label) and `TABLET_RELEASE_DEVELOPER_DIR` (its Xcode's
`Contents/Developer`). They're separate from CI's `TABLET_RUNNER`: a runner that builds pull
requests must never receive the signing secrets.

## Cutting a release

1. On `main`, set `MARKETING_VERSION` in `Config/Project.xcconfig` to the new version. Leave
   `CURRENT_PROJECT_VERSION` alone; the workflow sets the build number.
2. In `CHANGELOG.md`, date the version's heading (`## [0.1.0] - 2026-12-22`) and check its link at
   the bottom. That section becomes the release notes; without one, the release gets GitHub's
   generated notes.
3. Tag the commit on `main` that has both changes, and push the tag:

   ```sh
   git tag -a v0.1.0 -m "Tablet 0.1.0"
   git push origin v0.1.0
   ```

4. In **Actions > Release**, open the run and approve the deployment to `release`. The build
   takes about 15–30 minutes, most of it waiting for the two notarizations.
5. Open the draft release it creates. It has `Tablet-0.1.0.dmg`, `Tablet-0.1.0.dmg.sha256` and
   `Tablet-0.1.0-dSYMs.zip` (keep these to symbolicate crash reports). Download the disk image,
   [check it](#verifying-a-download), edit the notes if you like, and **Publish release**.
6. Publishing starts the Homebrew workflow, which commits `Casks/tablet.rb` to the tap. Check
   with `brew update && brew info --cask ajevans99/tap/tablet`.

### Prereleases

A tag with a suffix, such as `v0.2.0-rc.1`, makes a prerelease of the `MARKETING_VERSION` 0.2.0.
The draft is marked as a prerelease, the files are named `Tablet-0.2.0-rc.1.dmg` and friends, and
Homebrew isn't updated (unless you later turn it into a full release). Inside the app the version is 0.2.0 (macOS versions can't carry a suffix);
the build number tells release candidates apart.

### When something goes wrong

- **The build failed.** Fix the cause. If the tag still points at the right commit (a missing
  secret, a notarization outage), re-run the failed jobs. Otherwise delete the tag, push a fix
  and tag again:

  ```sh
  git push origin :refs/tags/v0.1.0 && git tag -d v0.1.0
  ```

- **The draft exists already.** Re-running replaces its files and notes. A published release is
  left alone; delete the release (and the tag, if the code changes) before releasing again.

## Dry runs

**Actions > Release > Run workflow** on `main` builds, signs and (unless you untick **Notarize**)
notarizes exactly as a release does, and uploads the files as a workflow artifact named
`Tablet-<version>`. It doesn't create a release, an attestation or a Homebrew update. It still
needs approval for the `release` environment; without notarization it doesn't need the
`ASC_*` secrets.

## Building locally

With your Developer ID Application identity in the login keychain, the scripts produce the same
files under `.build/release` (gitignored). macOS may ask once for permission to use the key;
choose **Always Allow**.

```sh
export DEVELOPER_DIR=/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer

Scripts/release/archive.sh                     # .build/release/export/Tablet.app
Scripts/release/verify-signature.sh .build/release/export/Tablet.app
Scripts/release/notarize.sh .build/release/export/Tablet.app       # optional, see below
Scripts/release/make-dmg.sh .build/release/export/Tablet.app .build/release/dist/Tablet-0.1.0.dmg
Scripts/release/notarize.sh .build/release/dist/Tablet-0.1.0.dmg   # optional
Scripts/release/verify-signature.sh .build/release/dist/Tablet-0.1.0.dmg
```

After notarizing both, add `--notarized` to the last check.

The scripts pick the team of the only Developer ID Application identity in your keychains; with
several, pass `--team`. The signing settings go on `xcodebuild`'s command line, overriding
`Config/Local.xcconfig`; anything else in that file, such as a bundle ID, still applies, so
`archive.sh` warns when it exists. To notarize locally, save the API key once and point the script
at it:

```sh
xcrun notarytool store-credentials tablet-notary \
    --key AuthKey_ABCDE12345.p8 --key-id ABCDE12345 --issuer <issuer ID>
export NOTARY_KEYCHAIN_PROFILE=tablet-notary
```

`Config/ExportOptions-DeveloperID.plist` uses manual signing with the "Developer ID Application"
certificate, so `xcodebuild -exportArchive` needs no Apple Account in Xcode. If you have
certificates for several teams, add a `teamID` key to a copy of it, as `archive.sh` does.

## Verifying a download

On any Mac:

```sh
shasum -a 256 -c Tablet-0.1.0.dmg.sha256
spctl --assess --type open --context context:primary-signature --verbose=2 Tablet-0.1.0.dmg
# Tablet-0.1.0.dmg: accepted
# source=Notarized Developer ID
gh attestation verify Tablet-0.1.0.dmg --repo ajevans99/Tablet
```

`gh attestation verify` confirms the disk image was built by this repository's Release workflow
from the tagged commit. After installing:

```sh
spctl --assess --type execute --verbose=2 /Applications/Tablet.app
codesign --verify --deep --strict --verbose=2 /Applications/Tablet.app
codesign --display --verbose=2 /Applications/Tablet.app 2>&1 | grep -E 'Authority|TeamIdentifier|flags'
```

From a checkout, `Scripts/release/verify-signature.sh --notarized --team <team ID>
Tablet-0.1.0.dmg` does all of the above for the image, the app inside it and the app's Quick Look
extension.

## Troubleshooting

**Missing secrets.** The first step lists every secret that's empty. Check the names, and that
they're environment secrets of `release` (or `homebrew`), not repository secrets elsewhere.

**"Tag v0.2.0 is for 0.2.0, but MARKETING_VERSION … is 0.1.0".** The tag is on a commit without
the version bump. Delete the tag, bump the version on `main`, and tag again.

**The certificate won't import.** Check the password. Make sure the `.p12` contains the private
key (export from **My Certificates**, not **Certificates**). A `.p12` made with OpenSSL 3 needs
`openssl pkcs12 -export -legacy …`, because macOS can't read its default encryption.

**"No valid Developer ID Application identity for team …".** `APPLE_TEAM_ID` doesn't match the
certificate, or the certificate has expired or been revoked. `security find-identity -v -p
codesigning` lists what's usable.

**Notarization status "Invalid".** The step prints Apple's log; its `issues` say what's wrong.
The usual ones, each of which `verify-signature.sh` checks before uploading:

- "The binary is not signed with a valid Developer ID certificate."
- "The signature does not include a secure timestamp."
- "The executable does not have the hardened runtime enabled."
- "The executable requests the com.apple.security.get-task-allow entitlement."

If a new dependency adds a binary, it has to be signed by the same export; check
`codesign --verify --deep --strict` on the exported app.

**Notarization fails to start (HTTP 401 or 403).** The Key ID, Issuer ID or key is wrong, the key
was revoked, or the team has an agreement waiting in App Store Connect or the developer website.

**Notarization takes a long time.** Most submissions finish in minutes; the script waits up to two
hours. Check [Apple's system status](https://developer.apple.com/system-status/). To look at a
past submission: `xcrun notarytool history` and `xcrun notarytool log <submission ID>` with the
same credentials.

**Stapling fails** with "Record not found" right after acceptance: the ticket hasn't reached
Apple's servers yet. The script retries four times over about a minute and a half; re-run the
job if that isn't enough.

**Gatekeeper says "source=Unnotarized Developer ID".** The file wasn't notarized or the ticket
isn't stapled. Check the notarization steps ran (a dry run can skip them).

**The Homebrew workflow fails.** A 404 means the release isn't published or a file name differs
from `Tablet-<version>.dmg`. "Authentication failed" or a 403 on push means `HOMEBREW_TAP_TOKEN`
expired or lacks Contents write access to the tap. Fix it, then run **Actions > Homebrew > Run
workflow** with the tag.

## What hasn't been verified

- **The workflows haven't run on GitHub.** They pass `actionlint` and the scripts pass
  `shellcheck`. Archiving, exporting, signing, making the disk image and verifying it were run
  locally on macOS 27.3 with Xcode 27.3 Beta 2 and a Developer ID identity in the login keychain.
- **Notarization and stapling** haven't been run; nor have the attestation, publishing a release
  or pushing to the tap.
- **The temporary keychain** was tested with a throwaway self-signed certificate, which checks
  the import and search-list handling but not signing with it.
- **The hosted image** has Xcode 27.3 as a release candidate (see [docs/ci.md](ci.md#runner)).
