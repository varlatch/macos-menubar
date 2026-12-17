# Releasing and signing

Pushing a `vX.Y.Z` tag on `main` runs
[`release.yml`](../.github/workflows/release.yml): it builds the universal
app, signs it with our Apple Developer ID, has Apple notarize it, checks the
result on a fresh Mac, and publishes `Varlatch-X.Y.Z.dmg` with `SHA256SUMS`.

## Who signs

| | |
| --- | --- |
| Certificate | Developer ID Application, issued by Apple's G2 Sub-CA |
| Team ID | `2S65PHTWUR` |
| Signing identifier | `com.varlatch.menubar` (the CLI's is `com.varlatch.cli`) |

[`scripts/apple-identity.sh`](../scripts/apple-identity.sh) holds both values
for the scripts. Keep them the same in every release. macOS ties the login
item, notification permission and Keychain decisions to them, so a change
looks like a different app.

## Cutting a release

1. Merge a pull request that gives `CHANGELOG.md` its `## X.Y.Z (date)`
   section. Wait for CI on that commit.
2. Tag the commit `vX.Y.Z` and push the tag.
3. When the workflow's last job, `published`, has passed, update the cask in
   [varlatch/homebrew-tap](https://github.com/varlatch/homebrew-tap).

**Nothing is published unsigned.** If signing, notarization or a check fails,
the run stops before the release exists, and there is no switch to skip a
step. Apple's notary service being down is such a failure: the signing job
tries three times, then stops. Once
[Apple's status page](https://developer.apple.com/system-status/) shows the
service is back, use **Re-run failed jobs** (possible for 30 days; it signs
the same build). Until then the previous release stays the latest.

## Where the keys are

The Developer ID key and the notary key are secrets of this repository's
`apple-signing` environment. GitHub hands them out only to a job that names
the environment, on a `v*` tag. Pull requests and branches are refused, forks
included. Only the `sign` job names it. That job runs no code from the build.

| Secret | What it is |
| --- | --- |
| `APPLE_DEVELOPER_ID_P12_BASE64` | The certificate, its private key and Apple's intermediate, as a PKCS #12 file |
| `APPLE_DEVELOPER_ID_P12_PASSWORD` | That file's password |
| `APPLE_NOTARY_KEY_P8` | An App Store Connect team API key, used for notarization only |
| `APPLE_NOTARY_KEY_ID`, `APPLE_NOTARY_ISSUER_ID` | Which key it is |

The certificate expires on 16 January 2028. Replace it here and in
varlatch/varlatch before then, or releases stop at the signing step. A new one
from the same team keeps the Team ID, so renewing changes nothing for users.
Apps signed and timestamped before it expired keep working. If the key leaks, revoke the certificate at
developer.apple.com. That also stops releases signed with it from opening, so
publish a newly signed release right after.

## Dry run

A run started by hand does everything except publish, and leaves the signed
disk image as the artifact `signed`. From a release tag:

```bash
gh workflow run release.yml --repo varlatch/macos-menubar --ref vX.Y.Z -f version=0.0.0
```

To try a change on `main` before any tag has it, a repository admin opens the
environment to `main` for that run and closes it again afterwards:

```bash
policies=repos/varlatch/macos-menubar/environments/apple-signing/deployment-branch-policies
id=$(gh api -X POST "$policies" -f name=main -f type=branch --jq .id)
gh workflow run release.yml --repo varlatch/macos-menubar --ref main -f version=0.0.0
# wait for the run's "sign" job to finish, then:
gh api -X DELETE "$policies/$id"
gh api "$policies" --jq '.branch_policies[] | [.type, .name] | @tsv'   # only: tag v*
```

## Checking a download

On any Mac, without secrets:

```bash
scripts/check-release.sh Varlatch-X.Y.Z.dmg X.Y.Z
```

It marks the file as a browser download and checks the signature, the Team
ID, the secure timestamp, the hardened runtime, the stapled notarization
ticket, Gatekeeper's verdict, the version and both architectures.
