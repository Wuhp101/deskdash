# Releasing deskdash Widgets

A release is `deskdash-Widgets-<version>.zip` (and its `.sha256`) on the repository's GitHub Releases page: the app for
Apple silicon and Intel, signed with a Developer ID, notarized by Apple and stapled. `scripts/release-widget.sh` does
the building, signing and notarizing in one command. Every step below is **the owner's**: they use the owner's Apple
Developer account, certificate and keychain, or publish under the owner's name. An agent may run
`scripts/release-widget.sh --unsigned` or `--check`, and nothing else here.

## Once, on the Mac that releases (owner, about 15 minutes)

1. **Developer ID Application certificate** (owner). Only the Apple Developer team's Account Holder can make one.
   Xcode → Settings → Accounts → the team → Manage Certificates → + → Developer ID Application. It goes into the login
   keychain with its private key. Check: `security find-identity -v -p codesigning` lists a
   `"Developer ID Application: ... (TEAMID)"` line. Keep a backup of it (Keychain Access → export .p12) somewhere
   safe; it never goes into the repository.
2. **App-specific password** (owner). account.apple.com → Sign-In and Security → App-Specific Passwords → +, named
   for example "notarytool".
3. **notarytool profile** (owner). Stores that password in the login keychain under a name the script uses:

   ```bash
   xcrun notarytool store-credentials deskdash-notary --apple-id YOUR_APPLE_ID --team-id TEAMID
   ```

   It asks for the app-specific password. Another name works with `DESKDASH_NOTARY_PROFILE=name`.
4. **Check** (owner, or an agent): `scripts/release-widget.sh --check` says "ready to release", or names what is
   missing. It builds and signs nothing.

## Each release (owner, about 20 minutes, most of it waiting)

1. **Bump `VERSION`** (owner, or an agent on request): `version=` for people (1.2.3), and `build=` up by one, always,
   even for a rebuild of the same version: macOS keeps offering the old widget list while it stays the same. Commit.
2. **Build, sign, notarize** (owner): `scripts/release-widget.sh`. About 5 to 10 minutes to build both architectures,
   then Apple's notary service, usually a few minutes. It stops with Apple's reasons (`xcrun notarytool log ...`) if
   the app is refused. With several Developer ID identities, name one:
   `DESKDASH_SIGN_IDENTITY="Developer ID Application: ..." scripts/release-widget.sh`.
3. **Check what it made** (owner, 2 minutes). The script runs these too; run them again on the zip's copy:

   ```bash
   cd "$(mktemp -d)" && ditto -x -k /path/to/dist/deskdash-Widgets-VERSION.zip . && spctl --assess --type execute --verbose=2 "deskdash Widgets.app" && xcrun stapler validate "deskdash Widgets.app"
   ```

   `spctl` should say `accepted` and `source=Notarized Developer ID`.
4. **Try it as a stranger would** (owner, 10 minutes; worth doing for the first release and after any change to
   the bundle or the LaunchAgent). On another user account or Mac, without deskdash built from source: download the
   zip from the draft release (so it carries the quarantine flag), unzip, move to Applications, open. Expected: no
   Gatekeeper warning beyond "downloaded from the Internet"; a "Background Items Added" notification; the General tab
   says the feeder is running within a minute; the widgets appear under "deskdash" in Edit Widgets and fill with data;
   turning the feeder off in the General tab removes it from System Settings → Login Items.
   On a Mac where `scripts/build-widget.sh` installed deskdash, remove that first (`scripts/build-widget.sh --remove`):
   its builds have far higher build numbers, and its LaunchAgent takes precedence over the app's.
5. **Publish** (owner). Push the release commit, then on GitHub: Releases → Draft a new release → tag
   `widgets-vVERSION` → attach `dist/deskdash-Widgets-VERSION.zip` and its `.sha256` → notes (what changed; link
   `docs/privacy.md`) → Publish. The README's install section is true from then on.

## What the script checks and makes

- Draws every widget page and board first (`scripts/check-widget-drawing.sh`) and stops at one that cannot be drawn:
  on a desktop that is a blank widget.
- Stops before building if the identity or the notary profile is missing, and says how to set each up.
- Builds the feeder (`swift build`), the app and the widget extension (`swiftc`, as `scripts/build-widget.sh` does,
  with the App Intents metadata) for arm64 and x86_64, joined with `lipo`; macOS 14 or later.
- Assembles `dist/deskdash Widgets.app` with the LaunchAgent at `Contents/Library/LaunchAgents/`, the version and build
  from `VERSION` in all three bundles, signs inside out with the hardened runtime and the entitlements in
  `Widget/Feeder.entitlements`, `Widget/Extension.entitlements` and `Widget/Host.entitlements`, and verifies the
  signature.
- Notarizes (`notarytool submit --wait`), staples, checks with `stapler validate` and `spctl`, and zips with `ditto`
  plus a SHA-256. The app carries `LICENSE` and `THIRD-PARTY-NOTICES.md` in `Contents/Resources`, and the zip carries
  them beside the app: the MIT license asks that every copy include it. It publishes nothing.
