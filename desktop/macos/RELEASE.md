# Desktop fork releases (Homebrew)

Fork-owned, signed + notarized desktop releases distributed via a Homebrew cask.
This is independent of BasedHardware's Codemagic/Sparkle pipeline; it uses your own
`Developer ID Application: Adam Sneed (66K48S8RD4)` cert and your own tap.

The app keeps the existing bundle id (`com.omi.desktop-dev`, "Omi Dev"), so your
auth/sign-in state and BasedHardware backend access are unchanged — only the build
is signed/notarized/distributed differently.

## One-time setup
1. Store notarization credentials as a keychain profile named `omi-notary`:
   ```
   xcrun notarytool store-credentials omi-notary \
     --apple-id <your-apple-id-email> \
     --team-id 66K48S8RD4 \
     --password <app-specific-password>
   ```
   App-specific password: appleid.apple.com → Sign-In & Security → App-Specific Passwords.
2. `gh auth status` must be authenticated (for publishing the release + cask).
3. Nothing for ffmpeg: `release.sh` runs `scripts/ensure-bundled-ffmpeg.sh`, which downloads the
   gitignored `Desktop/Sources/Resources/ffmpeg` (host arch, same source as upstream's Codemagic
   lane) when it is missing or does not run. `scripts/fork/redeploy-omi-dev.sh` does the same
   before `run.sh`, whose bundle audit rejects a build without it.
4. Tap repo already exists: https://github.com/adamlsneed/homebrew-omi

## Cut a release
```
cd desktop/macos
./release.sh --bump          # auto-increment patch from the latest release (0.1.0 -> 0.1.1)
./release.sh --bump minor    # 0.1.0 -> 0.2.0   (also: --bump major)
./release.sh 0.3.0           # or pin an explicit version
```
`--bump` derives the next version from the highest published `desktop-fork-v*` tag,
so you don't have to track the current number.
This builds `-c release`, signs with `Omi-Release.entitlements` (omits the
`get-task-allow` / `applesignin` entitlements that previously blocked notarization),
notarizes + staples, publishes a GitHub Release on `adamlsneed/omi` (tag
`desktop-fork-v<version>`), and updates the cask in the tap.

Run `release.sh` directly, with no PATH prefix. It puts `~/.hermes/node/bin` (when
present) and an npm 10 wrapper at `/tmp/npm10/npm` on its own PATH, creating the wrapper
from the npm 10 copy in `~/.npm/_npx` (or `npm install --prefix /tmp/npm10pkg npm@10`)
when `/tmp` was wiped. npm 12 fails `npm ci` against the committed lockfiles.

Release assembly reads SwiftPM's canonical `Desktop/.build/release` products
directory, including when it resolves to Xcode's `out/Products/Release`. It uses
the same resource normalization as development bundles for both legacy and new
SwiftPM resource layouts. Missing required frameworks, Node, or ffmpeg stop
assembly before signing.

Native dependencies must support the minimum macOS version declared in the app's
`Info.plist`. Homebrew libraries can require a newer system than the app. Select a
compatible WebP build using `PKG_CONFIG_PATH` before compilation, and set
`OMI_PCRE2_DYLIB` to the absolute path of a compatible PCRE2 dylib when the bundled
SDK ripgrep needs it. For example, with dependencies built for the app's deployment
target in a task-owned prefix:

```bash
PKG_CONFIG_PATH=/path/to/native-deps/lib/pkgconfig \
OMI_PCRE2_DYLIB=/path/to/native-deps/lib/libpcre2-8.0.dylib ./release.sh --bump
```

Since December 2026 Homebrew's libwebp/libsharpyuv (macOS 26) and PCRE2 (macOS 27)
fail that floor, so every fork build needs compatible copies. They live in
`~/dev/omi-artifacts/native-deps-macos14` (its README has the exact command and the
rebuild recipe): `PKG_CONFIG_PATH=$N/webp/lib/pkgconfig` and
`OMI_PCRE2_DYLIB=$N/pcre2/libpcre2-8.0.dylib`. libwebp must be the CMake build,
whose libsharpyuv reference uses `@rpath`; the autotools build fails the
dependency audit.

Both release and development bundle preparation audit every bundled Mach-O slice
against `LSMinimumSystemVersion` before signing. An invalid explicit PCRE2 path
fails instead of falling back to a different library.

Hard failures (nothing is published):
- A bundled native dependency requires a newer macOS version than the app declares,
  or its Mach-O deployment metadata cannot be validated.
- No `FIREBASE_API_KEY` in `.env.app.dev`/`.env.app`, the environment, or the installed
  app's `.env`. Without it sign-in against BasedHardware's hosted Firebase fails, and
  Sparkle would auto-install that broken build.
- Notarization not `Accepted`, or still in Apple's queue after 90 minutes
  (`notarytool --timeout 90m`). The error prints the submission JSON, including its id.
- Sparkle signing fails. The error is deliberately generic and never includes
  `sign_update`'s output, which can contain the key.

After publishing, the changelog consolidation runs in a temporary worktree on
`origin/main` (removed afterward), so the checkout you release from is never switched.
A failure there only warns; fragments stay pending for the next release.
The script leaves the changelog PR open. Complete its required metadata and let the
pre-push gate pass on its final head (Actions is off for the fork) before merging it
with a merge commit.
Existing release assets are never replaced. After partial publication, inspect
the published bytes and metadata before resuming only the missing steps.

Smoke-test without shipping:
```
SKIP_NOTARIZE=1 SKIP_PUBLISH=1 ./release.sh 0.0.1-test   # build + sign only
SKIP_PUBLISH=1 ./release.sh 0.1.0                         # + notarize, no publish
```

## Install / update (your OTHER Macs)
Homebrew is for the machines that just run the app, not your dev box. On your dev
Mac, use `./run.sh` (debug build from the working tree) — see `CLAUDE.md`/`AGENTS.md`.
```
brew install --cask adamlsneed/omi/omi
brew upgrade                                  # pulls new versions
```
Schedule `brew upgrade` via launchd if you want hands-off updates.

## Notes
- Installed fork builds auto-update through Sparkle: `release.sh` points the bundle at
  `https://raw.githubusercontent.com/adamlsneed/homebrew-omi/main/appcast.xml`, signs
  the zip with the fork's EdDSA key (private half in this Mac's login keychain, public
  half in `release.sh`), and prepends the item to `appcast.xml` in the tap repo next
  to the cask. `release.sh` reads the key with `/usr/bin/security find-generic-password
  -s https://sparkle-project.org -a ed25519 -w` and pipes it to `sign_update --ed-key-file -`
  (never to disk, logs, or argv). Keychain access is granted per binary path, and
  `sign_update` lands at a new path in every worktree build, so only `/usr/bin/security`
  holds access: click "Always Allow" once for it on the first run.
- Builds before 0.1.10 still carry upstream's feed and key, so that one hop needs `brew upgrade`; after it, the app downloads and installs on quit by itself.
  The cask sets `auto_updates true`, so `brew upgrade` leaves it alone unless `--greedy`.
- Lost the signing key? Run `Desktop/.build/artifacts/sparkle/Sparkle/bin/generate_keys`,
  put the new public key in `release.sh`, and ship one release via `brew upgrade` again.
- `release.sh` mirrors `run.sh`'s bundle assembly; keep them in sync if `run.sh`'s
  assembly changes on an upstream pull.
- The bundled `.env` is inherited from the installed app when the gitignored
  `.env.app*` aren't present, so auth config carries over.
