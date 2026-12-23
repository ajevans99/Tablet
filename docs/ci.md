# Continuous integration

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs on every pull request, on pushes
to `main`, and on demand. It's one job, **Lint, test and build**, so each run waits for a single
runner; every step runs even if an earlier one failed:

| Steps | What they check |
|---|---|
| Project format and Swift lint | `Scripts/check-project-format.sh` (the JSON project file is canonical) and `Scripts/format.sh --lint` (swift-format) |
| Test and build | `swift test` in `SQLiteCore` (generates the test corpus), a Release build of the Mac app, then checks that it's ad-hoc signed with the hardened runtime and the App Sandbox |
| Other platforms | Unsigned Release builds for generic iOS and visionOS devices, and a Debug Mac build with `TABLET_SWIFT_CONDITIONS=SIRI_AI_PREVIEW`, which compiles the Siri AI actions that releases leave out ([0018](decisions/0018-app-intents.md)) |

A newer push to the same branch cancels a run still in progress.

Hosted `xcode-27` runners are scarce: a job can wait in the queue until GitHub gives up on it,
with no runner ever assigned. The job ends cancelled, and the run cancelled or failed ("The job was
not acquired by Runner of type hosted"). [`ci-retry.yml`](../.github/workflows/ci-retry.yml)
reruns such a run, up to three attempts in all, as long as none of its jobs got a runner and it's
still the newest run on its branch. To stop a run for good, cancel it again after its third
attempt, or push a newer commit.

The performance budgets aren't checked in CI; see [Performance](../README.md#performance).

## Releases

Two more workflows publish Tablet. [`release.yml`](../.github/workflows/release.yml) runs when a
`vX.Y.Z` tag is pushed: it builds a Developer ID-signed, notarized disk image and creates a draft
GitHub release. [`homebrew.yml`](../.github/workflows/homebrew.yml) updates the cask in
`ajevans99/homebrew-tap` when that release is published. Unlike CI, they need secrets, which live
in the `release` and `homebrew` environments. See [docs/release.md](release.md).

## Runner

GitHub hosts an Xcode 27 image. The jobs use its `xcode-27` label and pin Xcode 27.3 with
`DEVELOPER_DIR`, because `xcprojformatter` ships only with 27.3 and later.

As of the image readme for version 20261216.0451.1
([`xcode-27-arm64-Readme.md`](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)):

- macOS 27.0.1 on Apple silicon; labels `xcode-27` and `xcode-27-xlarge`. The image is generally
  available ([actions/runner-images#15397](https://github.com/actions/runner-images/issues/15397)).
- Xcode 27.0, 27.1 (the default), 27.2 and 27.3 (build 27C47, a release candidate) are installed.
  27.3 is at `/Applications/Xcode_27.3_Release_Candidate.app`, with the stable symlink
  `/Applications/Xcode_27.3.app` that the workflow uses. The image policy replaces a patch
  version when a new one ships, and the symlink follows.
- The iOS 27.3 and visionOS 27.3 SDKs are installed, so building for those platforms downloads
  nothing. Building for a generic device needs no simulator.

Nothing in CI needs a secret or a paid Apple Developer account: the build uses the repository's
default ad-hoc signing, so pull requests from forks run the same checks.

### What hasn't been verified

- **The iOS, visionOS and Siri AI steps haven't run on GitHub yet.** They were run locally with
  Xcode 27.3 Beta 2, and the file passes `actionlint`. The Siri AI build needs `ToolIntent`, which
  is new in the 27.3 SDKs. The other steps have passed on the hosted image, where a run takes
  about 6 minutes once it gets a runner.
- **macOS 27.0.1.** Development and the tests ran on 27.3. The Xcode 27.0, 27.1 and 27.3 SDKs all
  declare SQLite 3.54.0, which suggests the same library, but tests that read query plans
  (`rowidRangeSeeksInsteadOfScanning`) would be the first to notice a different SQLite.

## Using a self-hosted Mac instead

If the hosted image stops providing Xcode 27.3, or you want faster runs, point the workflow at
your own Mac without editing it:

1. On an Apple silicon Mac with macOS 27 and Xcode 27.3 or later, add a runner
   (**Settings > Actions > Runners > New self-hosted runner**) and give it a label such as
   `tablet-mac`.
2. Under **Settings > Secrets and variables > Actions > Variables**, set:
   - `TABLET_RUNNER` to that label;
   - `TABLET_DEVELOPER_DIR` to its Xcode, for example
     `/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer`.
3. Delete both variables to go back to the hosted image.

The Release workflow has its own pair, `TABLET_RELEASE_RUNNER` and `TABLET_RELEASE_DEVELOPER_DIR`,
so that a runner that builds pull requests never gets the signing secrets.

**Security:** this repository is public, so a self-hosted runner executes code from pull requests,
including forks. Before enabling one, set **Settings > Actions > General > Approval for running
fork pull request workflows** to require approval for all external contributors, run the runner as
a dedicated macOS user with no signing identities or personal data, and prefer a VM you can reset.
