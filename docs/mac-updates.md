# Private Mac updates

Publish once from the development Mac. Private releases with an embedded updater enroll at the first start of the installed deskdash login service. This channel is for a single owner's Macs on one iCloud account. The separate public download does not join this channel. It never installs a missing dashboard, changes the service arguments or needs a Git checkout on the receiving Mac. The dock app stays in its existing directory alongside its settings.

## Before publishing

Set the [paired iPhone bundle identifier](iphone.md) on the publishing
Mac using `DESKDASH_PHONE_BUNDLE_ID` or a single line in
`~/Library/Application Support/deskdash/phone-bundle-id`. Use the main app ID,
without a widget suffix or iCloud prefix. A private release requires this value
and reads it once so a changed local setting cannot split the release between
different containers. This does not check ownership of the container or the
corresponding mobile build.

Run `sh scripts/test-fleet-pairing.sh` for isolated configuration checks.
Run `scripts/release-widget.sh --preview-fleet` on the build Mac to assemble
the universal dashboard, Widgets, feeder, extension and updater copies inside
a new directory under `.build`. This mode uses a fictional team and phone ID
and ad hoc signatures. It checks the architecture slices, bundle signatures,
release numbers and phone IDs without opening an app, contacting the private
channel or submitting anything to Apple. Do not install or distribute this
preview. It cannot validate Developer ID trust, notarization or migration.

## Publish

1. On one designated release Mac, set up the Developer ID Application identity and the notarytool profile described in [releasing.md](releasing.md). Only the owner signs, submits to Apple and publishes. Use a private iCloud Drive shared by the same Apple Account on the Macs. Do not share the updates folder with other people.
2. With committed changes on a clean `desktop-widget`, double-click [Publish Updates.command](../scripts/Publish%20Updates.command). Review the revision and type `PUBLISH` to authorize this release. No Git push is involved. The owner can run `scripts/release-widget.sh --check` separately to check signing prerequisites.
3. Wait for “Published”. The script builds universal apps, signs and notarizes them, staples their tickets and signs and notarizes the disk image. It verifies the publisher and copies the image before replacing `iCloud Drive/deskdash Updates/latest.json`. A local copy there can still be waiting to upload. Keep the publisher clock correct and serialize releases.

The publisher records the current index build and digest before signing. Under local
file coordination it checks both again before copying and before promotion. A changed
or pending index, an existing image at the destination or a failed digest check stops
publication. A failed copy can leave a hidden partial file. Only the named image in
the index is used by the updater. Coordination cannot serialize disconnected publishers
on different Macs. Keep one designated release Mac.

Run `sh scripts/test-fleet-publisher.sh` to exercise successive releases and competing
processes in a temporary folder with synthetic data, without signing or uploading.

## Automatic enrollment

The private image carries a signed updater inside both apps. A running dock service or widget feeder starts that helper in the background. It checks the enclosing app, service and version, then installs the per-user update job. An already enrolled Mac adopts a newer helper only after the active update has finished. Pausing removes the job but leaves the local helper in place. That combination suppresses automatic enrollment until the owner explicitly enables it again.

If the login service is still starting or its process is temporarily unavailable, the background
helper retries enrollment after delays of 2, 8 and 30 seconds. It releases the update lock between
attempts and checks for an explicit pause again. A failed signature or version check stops setup.
This runs inside the helper and does not block the deskdash app.

On the next service start, a registered job whose helper is missing or whose matching version failed to load gets another installation attempt. The helper verifies the installed app again. This does not override macOS background item permissions.

For a new private Widgets installation, copy deskdash Widgets.app to ~/Applications or /Applications, open it and allow its login service. Quit the settings app when finished. The background updater defers installation while that app is open. It also supports the original script-installed jobs. The dock still needs its normal dashboard installation and login job. Automatic enrollment never creates that service. macOS may ask for permission to access iCloud Drive or allow a background item.

## Migration for earlier versions

A Mac on a build without a helper or updater cannot execute an image merely because it arrived in iCloud Drive. For these Macs use the owner-approved installer once or an existing authorized management channel. Macs already running the first updater receive the embedded version through their normal check.

1. Keep the existing deskdash login service running. Open the new `deskdash-<build>.dmg` in iCloud Drive → deskdash Updates on each Mac. Check that it is your release and the expected developer. Double-click **deskdash Updates** inside the image. Do not launch the other apps from the image or drag them over your installation.
2. Choose **Enable and check now**. Allow iCloud Drive and background items if macOS asks. Allow the installed app access to its existing resources if asked after the signing change. Eject the image after setup. This first run establishes trust in the publisher. The updater is copied to `~/Library/Application Support/deskdash Updates/` and runs as the current user. No root helper, Git, Xcode or private key is required on receiving Macs.
3. Under **deskdash Widgets → Other Macs**, use **Look again** to check each reporting Mac’s build and last result. The update result and the Mac’s normal status travel separately. A sleeping Mac may have an old result. The first release of this UI must be running on the viewing Mac. A Mac without a shared machine ID has only a local result.

Start with one Mac. Verify that its original settings, widgets and status survived, then enroll the rest. For later app releases only repeat Publish. Open the installed **deskdash Updates** again to check now or pause. The ordinary public download and other teams’ apps are excluded.

## Operation and recovery

- The updater writes local `enrollment.json` under Application Support/deskdash Updates. If setup
  stops after copying the helper but before registering the job, the next signed service launch
  retries an interrupted installation. An explicit pause prevents both enrollment and scheduled
  checks, even if the job still exists. A legacy installation with a helper and no job remains
  paused because its previous intent is unknown. Use **Enable and check now** to resume.

- The per-user job `local.deskdash.updates` checks at login, on a change to the local index and hourly. iCloud can deliver the index first. If the index or image is missing or iCloud has not delivered the current copy, the background job requests a download and retries after delays of 10, 30 and 90 seconds. Before mounting the image, a service still starting or an open settings window for Widgets awaiting replacement uses the same bounded retry schedule. Each retry releases the lock while waiting, then checks for a pause and reads the index again. After the last attempt it waits for the next scheduled check. Invalid signatures and hashes do not trigger this retry loop. A Mac with an unmounted installation volume or an intentionally quit service should be brought online before checking again.
- The updater rejects symbolic links at the release directory, index and image, and reads only regular files. The index is under 4 KiB. Images are limited to 512 MiB and read in chunks of at most 1 MiB. The local cache is replaced only after the complete image passes both digest and publisher checks.
- The index carries only the numeric build and SHA-256. The agent derives the filename, checks the hash and verifies the signed disk image against the publisher team pinned in the local updater before mounting read-only. It verifies each staged app’s Developer ID, identifier, nested signatures, Gatekeeper assessment and signed release number. A build below the installed or recorded version cannot replace it.
- The updater stages and validates every required component and rechecks that their services are ready before replacing the first app. If an app fails staging or a service stops during staging, all installed apps stay in place. The updater checks readiness again immediately before each swap. After staging, a busy service defers the remaining work to the next scheduled check. A later restart failure can still leave different versions installed because each app has its own recovery journal.
- An atomic exchange on the destination volume leaves the old app in a unique sibling `.deskdash-history` subdirectory. Keep these archives private. The previous app returns automatically if restart or the initial process stability check fails. A local journal allows recovery on the next check after interruption. Each component updates separately. A failure later in normal use needs a corrected release with a higher build. The process check cannot establish that every widget rendered or iCloud delivered data.
- The Macs tab refreshes every minute while open. “Running build” requires a recent status report with the same private release number as the installation receipt. A stale report, an older app without a release number or a different running build shows installation history only. The private channel build is the number in the locally available iCloud index. A recent report with a release number is compared with that index independently of receipts. An absent receipt can mean the updater has never run, the receipt has not arrived or it was unreadable. It cannot establish enrollment. A match is evidence about the reported process and the index visible on this Mac only. The settings view does not verify an image, trigger an installation or establish whether a newer index is still syncing.
- The existing app data, history and login jobs stay in place. The updater stores local state, `last.json` and `agent.log` in its Application Support directory. Enrollment also allows it to write the release number, outcome and check time under `deskdash Updates/receipts/<deskdash machine ID>.json`. This is independent of the dashboard's status sharing toggle. Pause to stop future checks. Archives and old disk images remain until the owner moves them to offline storage.
- To test without signing or installing, run `swift test --filter UpdatesTests`. The tests use synthetic files and a fake restart. A real end-to-end check needs an owner-published image and an enrolled Mac.

## Check a paired release

On a Mac that can read both private folders, run this read-only check after opening the updated app on the iPhone. Replace the sample bundle identifier, expected Mac count, exact stamped revision shared by both builds and iPhone build number.

```sh
DESKDASH_PHONE_BUNDLE_ID=example.deskdash sh scripts/verify-fleet.sh 3 abcdef0 1.2.3
```

Exit 0 means the local snapshot is consistent. Each Mac needs a recent direct report with that revision and a running release matching both the private channel and its installation receipt. The recent phone receipt must independently count the same number of matching direct reports without gaps. Exit 3 means evidence is incomplete or inconsistent. This includes older clients without release fields, pending files and a delayed phone receipt. A missing confirmation does not establish that installation failed. Exit 2 indicates invalid arguments.

The diagnostic reports counts and channel build only. It cannot identify a particular phone, prove the distribution route, or establish that the same individual Macs were seen on both sides. Repeat after disabling a relay and after each successive update. Run `sh scripts/verify-fleet.sh --self-test` for isolated synthetic checks.
