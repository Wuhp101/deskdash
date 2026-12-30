# deskdash for iPhone and iPad

Your Macs on your iPhone: widgets for the Home Screen, StandBy and the Lock Screen, and an app that turns an iPhone
standing on the desk into a second screen for them. It reads the same folder the Macs already share
([other-macs.md](other-macs.md)): no server, no account, nothing listening on the Macs.

Each Mac shows when it last reported, CPU, memory, temperature, battery and agent counts when
shared. A delayed report cannot establish whether the Mac is asleep, disconnected or powered off.
Open the app for task names if the source Mac shares them.

## iPad and resizable windows

The app and widget target both device families. The app uses the available window size, including when
resized. Short landscape windows keep the clock beside the page. Taller windows keep the title above
the content. A large overview can include the work list if that page is enabled and has data. A wide
tablet window places the list beside the devices. The custom board uses the window orientation for
local column preferences. Hiding a Mac in the shared settings affects both phone and tablet.

## Setting it up

1. Open deskdash on the iPhone with iCloud Drive enabled. Run deskdash on each Mac signed in to
   the same iCloud account with publishing enabled. The app discovers its own container automatically.
2. When the container is unavailable, the foreground app checks again every minute. You can also
   choose a trusted folder in Files that the Macs publish to, or preview sample Macs. End the
   preview in Settings to return to real reports.
3. Add widgets from the Home Screen or Lock Screen widget gallery.

The app remembers an optional Files selection with a bookmark. Choosing or forgetting it invalidates
the previous report cache and resets alert baselines. An in-flight read from that selection cannot
populate the new selection. Demo reports stay separate. A normal foreground read runs every 15 seconds,
or every 3 seconds during downloads. A widget can fall back to cached data if iCloud is unavailable.
Background refresh only reports success after a new read. Local reads never advance a Mac's report time.

**Automatic discovery.** With the iCloud entitlement (see "On a real iPhone"), macOS keeps every
container of the iCloud account in `~/Library/Mobile Documents`, also those of apps the Mac does not have, so once the
iPhone app has opened, each Mac finds `iCloud~<app ID with ~ for .>/Documents` there by itself
(`RemoteFolder.phoneFolder`, for an app ID ending in `.deskdash`). It writes its status into it beside `share.folder`,
reads the other Macs from it while `share.folder` is "", and its iPhone tab edits the settings there. A Mac on an older deskdash does not write
there: update it. Until then an updated Mac copies the others' files from `share.folder` into the iPhone's folder
where its copy is older (`RemoteFolder.relay`), and an iPhone that had a folder chosen in Files reads that one too while
iOS still opens it, each Mac's newest file winning (`PhoneShared.folders`; Settings shows it under "Also reads"). Once
the app has iCloud, iOS refuses the bookmark made before, and the iPhone forgets it.

### Pairing a Mac build with a phone app

On the build machine, set `DESKDASH_PHONE_BUNDLE_ID` to the iPhone app identifier, for example
`com.example.deskdash`. Alternatively, store that identifier alone in
`~/Library/Application Support/deskdash/phone-bundle-id`. The Mac build scripts include it
in the app, feeder and extension before signing. The identifier is public bundle metadata.
Do not put credentials in that file. Standalone command-line runs use the environment variable.

Installed apps use only the pinned identifier. An unrelated app whose name also ends in
`.deskdash` cannot become the fallback destination. Without a pin, automatic discovery is off.
Explicit shared folders still work. Receiving Macs do not need the build configuration file.

## The second screen

Open the app with the iPhone on a stand. It shows every Mac together, then the sessions, then the plan limits, then
the tokens (today's, by agent and by Mac, and the last 7 days'), then each Mac on its own, turning a page every 15
seconds. Use the footer arrows to change pages or pause and resume with the center control. Upright, each Mac has its own row with a load summary and a last-report time. Sessions are grouped by
state with waiting first. Scroll vertically for the rest of a long list, or use the arrows below it to turn pages.
Dragging gives the current page a fresh interval before the next automatic turn.

On its side, as StandBy does, a large clock fills the left, with the date and how many sessions wait for you (or how
many Macs are online). The card on the right turns: every Mac on a line with its CPU and memory, the sessions, the plan
limits, tokens by agent, then each Mac with its rings. Lists show a count when more entries are available upright. The same footer controls work here.

Tap a Mac on either overview to see its latest report, CPU and memory history, temperature, disk and power
when available. The Mac settings app uses the same report. Values from a delayed or missing report are explicitly
historical. Open the waiting count for the sessions list. Back returns to the originating page and preserves
a manual pause. When the device list changes, a report stays attached to its identifier.

The phone widgets use deskdash-phone links. A device link selects a visible device by ID, and the summary
opens the overview or the waiting list. An unknown or hidden device shows no data. A link cannot select a file.

While open, the app rereads the folder every 15 seconds. The header shows the latest report from the visible Macs.
Reading unchanged files leaves that time alone. Pending downloads and read failures have separate indicators. A crossed-out cloud appears if all reports are stale, no Mac has
reported, or the last successful folder read was over 90 seconds ago. Settings › Data shows the folder read time.
A device report separates the source timestamp from the first local read of that sample. The delivery
label distinguishes direct writes and relays when known. A successful folder read does not prove
that any Mac produced new data.

If reports stop advancing, compare the status timestamps in both folders. On a failed iCloud write the Mac requests
the folder and existing file again and retries on its next publishing pass. The relay requests missing downloads
and waits to compare their timestamps before replacing files.

With session names off, the work page groups counts by Mac and state. The time shown is
the report time. It cannot tell when each individual wait began. An increase in waits on
one Mac triggers attention even if the total across all Macs stayed the same. A repeat
delivery or rename does not. Without details, a replacement wait at the same count
cannot be distinguished. When details are shared the app can also compare wait start times.

As the Mac's dashboard does, it calls you when a session starts to wait for you, or a plan limit becomes tight: it goes
to the sessions' or the limits' page, holds it for a minute, and an amber (or red) frame blinks around the screen for 20
seconds. A manual turn ends it. Paused pages and opened reports stay in place. What was already so when the app opened calls nothing. Settings adds a
short sound (the ring/silent switch silences it), turns off the page turning and the screen staying on; plug the
iPhone in if you leave it on.

## Settings, shared with the Macs

The gear opens the settings, and deskdash Widgets on any Mac has the same ones under Other Macs › iPhone. They are kept
in the shared folder as `settings/phone.json` (Sources/deskdash/PhoneSettings.swift): the pages and their order, how
long each shows, which Macs to leave off, the language, the night hours (the display turns dim and red, as StandBy
does; the Mac offers its own quiet hours), the screen staying on, the sound. Each side records which fields changed. A Mac changing the page order and a phone changing sound
can merge those edits even if iCloud delivers the files out of order. Within a field the latest revision wins.
A list is one field. Same-time edits use a random revision identifier as a tie breaker. Older versions
still write a single timestamp for all fields. A coordinated write merges the current file again before
saving. A corrupt file is left intact. This cannot recover an edit if iCloud drops every copy before any
reader sees it. The settings subfolder keeps these files out of the Mac status scan.

After reading the primary folder, the iPhone app and widget write `settings/phone-seen.json`.
iPad uses `settings/pad-seen.json` so its reads never refresh the iPhone timestamp. Each file describes
the latest writer in that device family. Two iPads still share a single marker.
The Mac's iPhone tab shows the reader build and the last successful scan's counts of direct,
relayed, unclassified and outdated reports, downloads pending and read errors. It excludes
local cached reports and secondary folders. The phone records its first observation after decoding
each report. A readable file that iCloud says is being replaced counts as pending. If it finishes
downloading before the scan reads it, the receipt counts the report once and clears the pending
entry. Repeated reads preserve the original observation time for the same source timestamp.
For recent direct reports only, the reader compares the exact stamped Git revision
with its own and returns counts for matching and missing revisions. The Mac derives
the differing count from the remaining direct reports. Different revisions can be
compatible, and matching revisions alone do not establish successful updates. No
individual Mac revision is copied into the receipt. Readers without a revision
omit the comparison. Check the Mac update receipts separately.

A read receipt does not confirm installation
on a particular phone or that a user opened a page. Old readers include fewer fields.
During continuous use each process writes about every five minutes, or after a minute
when the counts change. A failed write is retried on the next read. Settings › Data
on the iPhone shows when it last read the folder and when each Mac last wrote.

## My board

The board is optional and starts off. Open My board in iPhone settings or Other Macs → iPhone on
a Mac. Both edit the same card order, chosen Mac, visibility and layout preferences. Picking a Mac
board copies supported card kinds once in their original order. It never copies the board name,
account identifiers, meter arguments, symbols, or endpoint details. Later edits to the original Mac
widget board are independent. A blank board is skipped. The iPhone can override the shared column
counts locally. Narrow screens and accessibility text can reduce the number of columns.

In each card's menu, Full width gives that card its own row. Short rows share the available
width without empty slots. Hide when within limits requires an alert threshold. It hides a
card only after a valid reading falls on the safe side of the threshold. Missing or stale data
keeps the card visible. Disabling the threshold also shows the card. These options sync per
card independently of order and participate in board undo.

When the shared settings file is a placeholder or iCloud reports a pending download,
the writer requests the current copy and defers the save. On retry it reads the file
again under write coordination before merging. When the target directory is identifiable
and local storage is available, a failed edit on Mac survives closing the settings window.
The iPhone tab retries on reopening and on its periodic refresh. Moving or replacing
the target directory prevents automatic replay of the old draft.

When devices edit the board offline, each card kind has its own inclusion revision.
Reordering cards on one device cannot undo another device's addition or removal.
The newest order applies to the cards still present. Concurrent additions missing from
that order follow in a fixed order, independent of sync timing. A blank board removes
the cards visible to its editor. A card another device added independently can still
appear. Older editors continue to see the visible list, but their own list edits
apply to the entire board.

Automatic chooses a recently reporting Mac when available, preferring a stable device ID. A pinned
Mac is never silently replaced. The name and age above the grid identify the source. Device values
become unavailable when the source stops reporting. The time and date cards use the phone's clock.
Waiting counts in the heading refer to all visible Macs. The card counts refer only to the selected
Mac. Tap a device card for its report. A legacy client can still update the old fields. A current
client that retains the board revisions will merge them back on its next sync.

### Visibility after reconnecting

The hidden list syncs one Mac at a time. For example, hiding a laptop on the phone and a desktop on
the tablet while offline keeps both hidden once their settings merge. Showing the laptop again leaves
the desktop hidden. A delayed copy of an earlier hide cannot reverse that change. For simultaneous
changes to the same Mac, clients use the revision time and then a random edit identifier to agree.
Older clients that write only the whole list can still replace multiple choices in one edit.

While the iPhone settings tab is open on Mac, it checks the folder each minute. If a different copy
arrives, it merges the two versions and writes the result under file coordination. It skips missing
or unreadable settings during this check. This requires at least one current client to retain each
edit until it can merge. It cannot recover changes lost from all copies.

## Token coverage

The totals describe recent reports. If a Mac stops reporting, its counts leave the total
until a fresh report arrives. This can lower the displayed total even though no history
was erased. Reports must be from today and match the receiving device’s local day and
seven-day boundaries. Older clients do not record boundaries. Same-day readings from
those Macs are included with an unverified-period count. Missing or inconsistent
readings are excluded. Percentages use all reported tokens in the period, so the
named agents can add up to less than 100% when a breakdown is incomplete.
Codex counts represent local Codex activity and cannot establish usage in ChatGPT chat.

## The widgets

One widget, **Your Macs**, in every size:

| Size | Shows |
| --- | --- |
| Small | how many sessions wait for you and on which Macs, or the first Mac's CPU and memory |
| Medium | three Macs side by side |
| Large | four Macs and the total waiting across all visible Macs, or the tightest plan limit |
| Lock Screen, circular | waiting sessions or Macs with recent reports |
| Lock Screen, rectangular | counts of recent and delayed reports and known waiting sessions |
| Lock Screen, inline | waiting sessions or Macs with recent reports |

A device column opens its Mac. Other taps open waiting work when present, the first visible Mac
for a small widget without waits, or the overview. Each new widget link starts its own inspection.
Return goes to the dashboard, without retracing older widget taps. Invalid or ambiguous links
leave the current inspection unchanged.

Lock Screen timeline entries contain aggregate counts only. They omit device names, task titles,
usage and plan details. The rectangular view omits zero waiting when activity counts are missing.
Home Screen and StandBy widgets can show device names and are marked privacy sensitive.
Each Home Screen entry keeps only the rows for its size, plus the total waiting count.
The large widget can show one meter when no waiting session is reported. Task names stay
out of the timeline even when the app can show them. See [privacy details](privacy.md#other-macs-the-shared-folder).
A widget judges each Mac as of its own last read, for up to an hour: a Mac that was reporting then keeps its
figures, with their age once they are over five minutes old, and one that was already silent shows as such.
The timeline includes freshness transitions and fallback entries for 30 minutes, then a few up to six hours. These
re-evaluate the same snapshot without claiming a new sync. iOS decides when a widget redraws: usually every 15 to 30 minutes, sooner after the app has been open. The app asks
iOS for background time to reread the folder, which iOS gives when it sees fit. For figures by the second, open the
app.

## Building

`scripts/build-phone.sh` builds the app and its widget extension with swiftc and Xcode's iOS SDK, without an Xcode
project, as `scripts/build-widget.sh` does for the Mac:

```sh
scripts/build-phone.sh --preview     # isolated simulator bundle, no install or codesign command
scripts/build-phone.sh --demo        # build, install on the booted simulator, open with sample Macs
scripts/build-phone.sh --gallery     # every widget size, side by side, with sample Macs
scripts/build-phone.sh --install     # build, install and open, reading the folder you choose
```

To try real files in the simulator, copy a Mac's status files into the simulator's On My iPhone storage (a `deskdash`
folder there) and choose it in the app.

The sources: `Phone/Shared` (the folder's reading, the snapshot the widgets read, the views both draw),
`Phone/App` (the second screen and settings), `Phone/Widgets` (the widgets). They use the Mac's Foundation-only
files unchanged (`RemoteStatus.swift`, `Meter.swift`, `Words.swift`...), and the same word tables
([translating.md](translating.md)).

## Paired Apple Watch

The TestFlight archive includes a watchOS 10+ companion. Once it is installed on a paired Watch,
open the phone app to load reports. The Watch shows anonymous counts grouped by report age.
It uses the same time limits as the phone and recalculates them every minute while visible.
Opening the Watch does not wake a Mac or force an iCloud refresh. An empty display can also mean
that the phone has yet to deliver a snapshot. Check the phone before inferring a device outage.

The companion uses WatchConnectivity application context. Phone refreshes replace the previous
summary. Changing the selected folder, switching to demo or hiding a Mac changes the next summary.
Background delivery is opportunistic. Verify on hardware by hiding and restoring the last Mac,
disconnecting the Watch across a reporting deadline and reconnecting it. Compare with the phone
after the next delivery. Verify a first install and a reinstall separately. The standalone
`scripts/build-phone.sh` build does not include the Watch app.

## TestFlight for iPhone

Use [Apple’s app record checklist](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/).
The owner creates or reuses one iOS record matching the existing app identifier. The WidgetKit extension
keeps its own App ID ending in `.widgets` inside that record. Keep both IDs on the same team with the
same iCloud Documents container (`iCloud.BUNDLE_ID`) and keychain group (`TEAM.BUNDLE_ID.shared`).
The embedded Watch app uses a third identifier, `BUNDLE_ID.watchkitapp`, on the same team.
It requires no iCloud or shared keychain entitlement. Verify provisioning before distribution.
`DESKDASH_WITHOUT_WATCH=1` leaves the Watch app out, for a team that has not registered that identifier.

* Run `scripts/testflight.sh --check` for a local arm64 Release archive with sample IDs and signing disabled.
  This checks the app, embedded widget, Watch companion, symbols, languages, metadata, privacy manifests and requested
  entitlements. It cannot check Apple provisioning or acceptance. It requires full Xcode.
* Owner only, on a clean `desktop-widget` checkout, double-click
  [Prepare TestFlight.command](../scripts/Prepare%20TestFlight.command). The launcher reads literal
  `TEAM` and `BUNDLE_ID` assignments from the existing ignored `Phone/device.env`. Check all three IDs and
  the revision. Typing `ARCHIVE` allows Xcode automatic provisioning and signing with your signed-in team.
  Xcode may create signing assets. No API key, device list or Ad Hoc page is used.
* All three targets get the app version from their plists and one build number (UTC day since 2025-01-01
  inclusive, hour, minute). Wait for the next minute before rebuilding for another upload.
  A temporary Xcode project and archive live under `.build/testflight.*/`. After local verification the
  script opens the signed archive in Xcode. Only the owner uploads via Distribute App → App Store Connect.
  Confirm the destination, app ID, widget and iCloud entitlements. Resolve export compliance as applicable.
* After processing, create an internal group in TestFlight, enable automatic distribution, add yourself
  and check that this build is available. Accept the invitation and install with TestFlight. Enable automatic
  updates on the phone. Keep the existing app installed during migration. Verify settings, all Macs, the
  last-report timestamps and a widget tap. Compare the phone's `settings/phone-seen.json` build with
  the archive revision after opening the app. This marker can lag five minutes. Each build expires in 90 days.

Mac releases remain independent via [Publish Updates.command](../scripts/Publish%20Updates.command).
Do not use a combined Mac/Ad Hoc launcher for TestFlight.

## Direct installation and Ad Hoc fallback

A simulator build needs no account. The direct-install scripts use an Apple Developer account and its App Store Connect API key
(Users and Access › Integrations, role Admin or App Manager), kept outside the repository.

1. Put your team, an app ID of your own and the key in `Phone/device.env` (gitignored); `scripts/build-phone.sh --help`
   lists every line:

   ```sh
   TEAM=ABCDE12345
   BUNDLE_ID=com.example.deskdash
   ASC_ENV=~/.appstoreconnect/team.env     # ASC_KEY_ID=, ASC_ISSUER_ID=, ASC_KEY_PATH=
   DEVICES="Your iPhone"                   # registered iPhones, by name; all of them if left out
   ```

2. Either:
   - `scripts/build-phone.sh --adhoc`, with `ADHOC_DIR` (a folder your web server serves over HTTPS) and `ADHOC_URL`
     (its address) in the file. It writes an install page there; open it in Safari on the iPhone and tap Install. No
     cable, no Developer Mode.
   - `scripts/build-phone.sh --device`, with the iPhone connected and Developer Mode on (Settings › Privacy & Security ›
     Developer Mode). It installs and opens the app.

`scripts/phone-profiles.py` makes what is missing through the API: the App IDs `BUNDLE_ID` and `BUNDLE_ID.widgets` and
a profile for each (reused while valid, made again a month before it runs out). An iPhone must already be registered
with the team: connect it to Xcode once, or add it on the developer website. The app and its widgets share their data
through the keychain group `TEAM.BUNDLE_ID.shared`, which every profile allows, because an app group can only be made on
the developer website.

For the iCloud folder (nothing to choose), the App IDs need an iCloud container, which the API cannot make either:
on the developer website, Identifiers › iCloud Containers › + `iCloud.BUNDLE_ID`, then on both App IDs tick iCloud,
press Configure (or Edit) and tick that container. The script then sees it in the new profiles and signs with it; the
old profiles turn invalid when the App IDs change, and it makes new ones. An ad hoc profile lasts a year: run the script again to renew it.

### Foreground alerts

Choose a threshold beside each gauge or today's token count on either device. Each rule starts off
and syncs independently. Percentages use the displayed whole percent. Battery alerts count down,
other limits count up. The first valid sample for a source or changed rule sets a silent baseline.
An active gauge rearms after three points of recovery. Daily usage requires a verified reporting
window and alerts at most once per observed day for an unchanged source and rule. Replayed,
stale or missing samples cannot rearm alerts. The highlight reflects the latest value even when
the chime is suppressed. Waiting and plan alerts have independent switches. These are in-app
alerts on iPhone and iPad, with no push delivery. Night hours suppress sound.

Tap **Review alerts** while the frame is showing to see waiting work on the affected Macs, the
plan windows that crossed a threshold and the board cards that triggered. The review combines
simultaneous alerts and stays open until you return. New events join without another chime while
reviewing. It resolves identifiers against the current visible reports and active rules. An empty
review can mean a missing report, a changed rule or recovery. It does not prove a task finished.
The routes are held in memory and cleared on a source change. They are never added to a widget URL.
Updated reports and setting changes can retire a banner or remove a review item even while
rotation is paused or settings are open. Turning alerts back on does not restore dismissed routes.
After showing a hidden Mac, its first readable waiting count establishes a silent baseline.
Changing visibility also resets the baseline for merged plan readings because their source can change.

The shared editor keeps the last 30 board changes in memory while open. Undo and redo write a
fresh revision for the affected settings. Changing a different preference leaves history intact.
If the board has changed elsewhere, the editor disables the previous history to avoid replacing
the incoming layout. Per-iPhone overrides are separate from shared board edits.

## Groups of your own meters

On the limits page, two or more of your own meters that share a `group` ([meters.md](meters.md)) show as one card,
above the plan limits and in the order their file gives them, rather than as separate bars sorted by how little is
left. The first meter is the headline, with its `label` and "value / limit"; its dot and figure turn red at its
critical level, and at a value of 0 the label alone is shown. The first meter's `plan` is the line under it. Each
other meter is a row: its `label`, "value / limit unit", and a bar of the share reached when it has a `limit`. A tap
folds the card to its headline and back; the choice is kept on the iPhone. The landscape page lists each group's
first meter before the plan limits.

While such a group is on it the limits page is titled "Progress and limits". On the Macs page, the card of the Mac
that reported a group carries that group's headline under its name. With `share.sessionNames` on, that Mac's
sessions are listed by name on the Agents page instead of as a count.
