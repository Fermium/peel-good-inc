# Releasing Peel Good Inc.

The bundle is `Peel Good Inc.app`: executable `Contents/MacOS/PeelGood`, bundle id `com.fermium.peelgood`
(Share extension `.share`, CLI `.cli`, MCP relay `.mcp`), repo `peel-good-inc`, the `peelgood` CLI, and the
support/log folders `~/Library/{Application Support,Logs}/Peel Good`. On first launch the app moves the
folders and copies the UserDefaults of the old name's bundle id over (see `Sources/PeelGoodApp/DefaultsMigration.swift`).

Drafts for copying into the `peelgood` repo (`.github/`, `scripts/`) and a separate
`homebrew-tap` repo.

```
.github/workflows/release.yml   tag v1.2.3 -> build -> sign -> notarize -> DMG/zip -> Release -> bump tap
scripts/release-build.sh        universal build, version injection, Developer ID + hardened runtime
scripts/make-dmg.sh             hdiutil DMG with an /Applications symlink, then signs it
scripts/notarize.sh             notarytool submit --wait (API key), prints the log, staples
scripts/entitlements/*.entitlements   PeelGood (none), Share (sandbox), Helper (none)
homebrew-tap/Casks/peel-good-inc.rb  the cask (the workflow rewrites version + sha256)
homebrew-tap/Formula/peelgood.rb optional: the CLI built from source
```

Owner: the `fermium` GitHub org (Fermium Ltd). It is set in
`release.yml` (`TAP_REPO`), in the cask `url`/`homepage`, and in the formula. Commit
`Package.resolved` too, because the SwiftPM cache key hashes it.

## Bundle layout

```
Peel Good Inc.app/Contents/
  MacOS/PeelGood            main executable (hardened runtime, not sandboxed)
  MacOS/peel-good-mcp        MCP stdio shim, copied when Package.swift has that product
  Helpers/peelgood          CLI. It can't go in MacOS/: "peelgood" and "PeelGood" are the same name on case-insensitive APFS
  PlugIns/PeelGoodShare.appex   Share extension (sandboxed, as all app extensions must be)
  Frameworks/Sparkle.framework  updates, from fermium.ltd.uk/apps/peel-good-inc/appcast.xml
```

Signing goes from the inside out, without `--deep`: helpers, then Sparkle (its helpers first), then the appex, then the app.
Each piece gets its own entitlements, plus `--options runtime --timestamp`. Outside the
sandbox, printing (`lp`, `lpadmin`, CUPS) and a local Hummingbird listener need no
entitlements. `com.apple.security.print` and `network.server` only apply to sandboxed code.

## One-time setup

1. **Apple Developer Program** ($99/yr). The Account Holder creates a **Developer ID
   Application** certificate: Xcode > Settings > Accounts > Manage Certificates > + , or
   developer.apple.com > Certificates.
2. **Export the .p12.** In Keychain Access > My Certificates, right-click
   "Developer ID Application: … (TEAMID)", choose Export, and set a strong password.
   `base64 -i DeveloperID.p12 | pbcopy`
3. **App Store Connect API key** (for notarization). Go to App Store Connect > Users and Access >
   Integrations > App Store Connect API > Team Keys and add a key with the *Developer* role.
   Download `AuthKey_XXXX.p8` (you can only download it once). Note the Key ID and the Issuer ID.
   `base64 -i AuthKey_XXXX.p8 | pbcopy`
4. **Create the tap repo**: a public repo `<owner>/homebrew-tap` containing the files in `homebrew-tap/`
   (`Casks/peel-good-inc.rb`, plus `Formula/peelgood.rb` if wanted) from `homebrew-tap/`. Homebrew maps
   `<owner>/tap` to `github.com/<owner>/homebrew-tap`.
5. **Tap token**: a fine-grained PAT, limited to the repository `<owner>/homebrew-tap`, with
   Permissions > Contents: Read and write. Set it to expire and put a renewal reminder in the calendar.
6. **GitHub secrets** in the `peelgood` repo (Settings > Secrets and variables > Actions):

| Secret | Value |
|---|---|
| `DEVELOPER_ID_P12` | org secret: base64 .p12 of **Developer ID Application: Fermium LTD (26GT67Z7CV)** |
| `DEVELOPER_ID_P12_PASSWORD` | org secret: its password |
| `NOTARY_KEY_P8` | org secret: base64 of the App Store Connect API key `AuthKey_LK47Z2W726.p8` |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | org secrets: that key's id and issuer |
| `TAP_GITHUB_TOKEN` | the fine-grained PAT from step 5 |
| `SPARKLE_ED_KEY` | repo secret: this app's EdDSA key that signs updates (`generate_keys --account peel-good-inc` in Davide's keychain). It matches `SUPublicEDKey` in `scripts/info-plists.sh` |

The five signing secrets are Fermium org secrets shared with the six Mac app repos. The workflow signs with the
identity's SHA-1, read from the imported keychain, so no secret has to spell its name. A tag without them fails
instead of publishing an ad hoc build. Run the workflow by hand (Actions > release > Run workflow) to sign and
notarise a test build without releasing it.

The Developer ID certificate expires on 30 Dec 2027. Renew it in the Apple Developer account (Fermium LTD), export
the .p12 with a new password and set the two `DEVELOPER_ID_P12*` org secrets again.

Launch a build from an agent or script with a clean environment, so it outlives the session that started it:

    env -i HOME=$HOME USER=$USER LOGNAME=$LOGNAME PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR=$TMPDIR /usr/bin/open -a "/Applications/Peel Good Inc.app"

The workflow generates the temporary keychain's password at random, so it needs no secret.
Optionally, move the secrets into a protected `release` environment that only accepts `v*` tags.

## Cutting a release

```sh
git tag v1.2.3 && git push origin v1.2.3
```

`CFBundleShortVersionString` = `1.2.3` (from the tag); `CFBundleVersion` = the workflow run
number, which always increases. A manual run (`workflow_dispatch`) builds `0.0.0` artifacts
only. Notarization usually takes 1–10 minutes per submission. There are two submissions,
the app zip and then the DMG.

Local dry run without credentials (ad hoc, no notarization):

```sh
VERSION=1.2.3 BUILD_NUMBER=1 scripts/release-build.sh
scripts/make-dmg.sh "build/release/Peel Good Inc.app" build/release/PeelGoodInc-1.2.3.dmg
```

### Relaunching the installed app from an agent's shell

Don't run a plain `open -a "Peel Good Inc."` from an agent (Orca worker, bot or terminal). `open` hands the
shell's environment to the app, including Orca's `ORCA_PROVIDER_TREE`. When that agent's session ends, Orca's
`orca-provider-exec` signals every process carrying its token, and that includes the app. On 29–30 Nov this
happened three times (issue #21): SIGKILL two minutes after the 0.7.3 release relaunch, then SIGTERM an hour or
half an hour after a bot's relaunches. No crash report and no log line, and Downloads went unwatched. Start the
app with a clean environment instead:

```sh
env -i HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$TMPDIR" \
    /usr/bin/open -a "/Applications/Peel Good Inc.app"
ps eww -o command= -p "$(pgrep -x PeelGood)" | tr ' ' '\n' | grep -c '^ORCA'   # 0
```

Since the fix for #21 the log says how each run ended: `quitting: Quit`, `quitting: SIGTERM from orca-provider-exec[pid]`,
or, at the next launch, `the last run (…) ended without quitting` after a SIGKILL or a crash.

## How users install

```sh
brew install --cask fermium/tap/peel-good-inc   # app + `peelgood` CLI on PATH
brew upgrade --cask peel-good-inc
brew uninstall --zap --cask peel-good-inc            # also removes prefs, logs, app support
```

Without Homebrew, download `PeelGoodInc-x.y.z.dmg` from Releases and drag the app to Applications.
Users who only want the CLI, built from source: `brew install fermium/tap/peelgood`.
