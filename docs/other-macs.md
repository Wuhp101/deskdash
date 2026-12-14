# Other Macs

See your other Macs on this one's desktop: whether each is online, its CPU, GPU, temperature, memory and storage, the
agents that need you or are working there, and the tokens used there today. There is no server and no account: every
Mac writes a small status file into a folder they all see, and reads the others' files there. Use a folder your own
sync already shares between your Macs: iCloud Drive, Dropbox, Syncthing, or a share on your NAS.

What the file holds, and where it goes, is in [privacy.md](privacy.md#other-macs-the-shared-folder).


## Choose what this Mac shares

In Other Macs, use the controls for this Mac. System and battery readings (`share.systemMetrics`),
session counts (`share.activity`), plan limits (`share.allowances`) and token totals (`share.usage`)
start enabled. Titles and projects need both activity and `share.sessionNames`. Custom meters
(`share.customMeters`) start disabled even on upgrade. Their labels and IDs can reveal filenames.
These choices apply to this Mac's reports in both destinations. Device ID, display name, build and
timing remain visible while publishing is on. Set a neutral display name if needed.

Relayed reports keep the originating Mac's categories. Both paths strip process and volume names,
session details, local meter paths and receiver timestamps. Turning off `share.publish` also stops
this Mac from relaying. Older copies can remain on receivers.

## Reading activity counts

With activity sharing on, current Macs include counts for failed, interrupted and cancelled work
and for replies that ended without evidence of task completion. These counts work with session names
off. The breakdown is part of the older “other” count. Adding both would double-count those sessions.
A missing breakdown leaves unnamed work in that group unknown. Empty activity objects do not establish
that the Mac has zero tasks.

Compact desktop summaries prioritize waiting, failure and interruption. When more than three active
states are present, the third group combines the remaining counts under “Other”. The list shows each
state separately. A reply ending by itself never moves a task into “Done”.

## Reading usage totals

Open a recent device report on either platform to see its usage status. A sender
can report a scan in progress, incomplete data, an unverified reading or no recorded
usage. A missing reason on an older build or a Mac that omits usage appears as
“Not in report”. An empty log cannot establish zero billable activity. Receivers
ignore unknown reasons and do not use a reason as a count.

Status publication and token scans run separately. New senders include the scan time.
After wake the Mac discards in-flight results and starts another scan. When publication
is due during a scan, the Mac waits up to five seconds, then publishes the other categories
without usage and checks again within a minute while awake. If a file that contributed
to today's total disappears or cannot be read, deskdash keeps its local cursor and
withholds current usage until the evidence can be checked again.

A malformed Claude, Codex or Muse usage row can leave a readable file with a partial
count. The Mac retains readable history and withholds the current usage report if
the affected day falls within the last seven calendar days, including today. When
the timestamp cannot be decoded, it uses the file modification day as a proxy.
Older damage can still affect longer historical totals. A provider comparison
rejects a damaged scan regardless of the selected dates.

Appending another valid record does not clear a skipped row. A nonempty replacement
or a same-size or shorter rewrite with a new file version triggers a full replay
to rebuild response IDs and cumulative counters. An empty replacement or unfinished
last record cannot establish a repair. A growing in-place rewrite can look like
an append and may need a fresh scanner to recognize the repair.

A folder that cannot be listed may contain previously unseen activity. A failed directory
read blocks current usage and provider comparisons, even when other logs still load.
Restoring directory access triggers a full pass at the next scan. A directory enumeration
error on a readable mount is checked again within the usual five-minute full scan cycle.
Optional folders that have never existed, such as a future day or an unused tool, are skipped.

A newly discovered unreadable log modified within the last 24 hours can contain today's
activity even if no previous scan counted it. It also blocks current usage. Quick scans
retry pending files directly, even when the parent directory is unchanged. A damaged
compressed archive is retried when it changes or on the next full scan. An older file
that never contributed to today can still affect historical coverage. The local audit
reports incomplete reads without disclosing paths. These checks cannot detect a source
that was never present or a log format the scanner does not recognize.

A fresh CPU sample cannot extend a token reading past ten minutes or local midnight.
A scan more than 30 seconds ahead of the report or receiver is ignored. The ten-minute
window allows two normal five-minute scan intervals. A Mac with no counts in seven days,
or a mismatch between today’s retained history and its scanned counts, omits its usage.
Other categories remain independent. Older reports without a scan time still rely on
the report date and the reporting Mac’s availability.

The seven-day window includes today. A tool’s daily count cannot exceed its weekly count.
If the weekly breakdown omits some tools, their combined daily counts must fit the unclassified
part of the week. An inconsistent usage report is excluded from device totals and relays.
Local widgets also require nested daily, seven-day, 30-day and lifetime totals.

A dash for today means there is no measured count to show. Seven-day totals may still
include retained history. The iPhone groups counts without a tool breakdown under
Unclassified. Totals describe records on the reporting Macs and may include accounts
used on more than one machine. Use the local `tokens --audit-day` command to investigate
a discrepancy before comparing with any account-level statement.

## Two Macs with deskdash Widgets

On each Mac:

1. Open deskdash Widgets → **Macs**.
2. Press **Use iCloud Drive** (it makes `iCloud Drive › deskdash`), or **Choose…** a folder another sync shares.
   Choose the same folder on every Mac. The first time, macOS asks whether deskdash Widgets may use iCloud Drive, and
   a little later whether deskdash Feeder may: allow both, on that Mac.
3. Give the Mac a name if its computer name is not the one you want to see. Leave **Include session names** off
   unless you want the other Macs to see what each session is called.

Within a minute each Mac writes its file, and within another the other Mac lists it under **Macs found**. Then add the
**Other Macs** widget (right-click the desktop → Edit Widgets → deskdash). The rotating widget turns to an "Other Macs"
page too, whenever there is another Mac in the folder; untick it in the Pages tab to leave it out.

A report becomes stale after 5 minutes, or 7 minutes if the Mac reports every 5 minutes.
The iPhone marks the first 10 minutes past that threshold as delayed and then shows no update.
It keeps the last report time. A stale file alone cannot establish whether the Mac is asleep or disconnected.
While the Mac is awake, the feeder checks the shared folder for reports to relay to the iPhone every minute,
even with the screen locked. This is independent of local sampling and preserves the original timestamps.
The widget feeder schedules a fresh publication on wake or return. After a write failure it retries
on the next minute even in slow mode. In the phone folder, `phoneDelivery` records how this copy arrived
(`direct` or `relayed`). Missing means unknown. A direct write alone does not confirm receipt on the phone.
A Mac whose file is over 30
days old is left off the widgets; delete its file to forget it for good.

## Reading a report

Click a device in the Macs widget, its name in Other Macs, or Details in Overview. Back closes the report.
The rotating widget keeps previous, pause or resume, and next in the footer, leaving each device clickable.
A pause holds the page while data keeps refreshing. Each size shares its rotation state.

CPU load changes from green to amber at 60% and red at 85%. Memory color follows the system pressure
level, independently of the used percentage. Missing measurements show a dash. The timestamp belongs to
the reporting Mac. A recent report does not verify that the Mac is reachable right now.

**First read** records when the receiving app first observed that sample in its current cache.
It can be later than iCloud delivery, for example if the app was suspended. The display clock and
subsequent folder checks do not change it. A direct copy replaces a relayed copy with the same
source time without losing the first observation. This local time is stripped on publication and relay.
Samples more than two minutes ahead of the receiving clock are set aside until a plausible timestamp
is available. A late copy of an older sample cannot replace a newer cached observation.

## A Mac that runs the dock dashboard

The dock screen's app (`deskdash`, without `widgets`) writes the same file but shows no other Macs. It has no Macs tab:
set the folder in its config (`config.json` in the deskdash checkout, or the file its login service names):

```json
"share": {
  "folder": "~/Library/Mobile Documents/com~apple~CloudDocs/deskdash",
  "name": "Mac mini"
}
```

It picks the change up within two seconds and writes its status once a minute while anything changes. Being a
program started by launchd, it may be the one macOS asks about iCloud Drive: answer it at that Mac (or over Screen
Sharing). If the folder is not there yet, it says so once in its log (`~/Library/Logs/deskdash.log`) and keeps trying;
make the folder in Finder, or set the same folder on a Mac with deskdash Widgets first and let iCloud bring it over.

## Checking it

`deskdash share [--config FILE]` prints what this Mac would write and what the folder holds: each other Mac with when it
last wrote, files still coming down from iCloud, and any file that cannot be read. It writes nothing.

## Settings

| Key | Default | |
|---|---|---|
| `share.folder` | `""` | The shared folder. `""` writes and reads nothing |
| `share.name` | `""` | What the other Macs call this one; `""` is the computer's name |
| `share.publish` | `true` | Write this Mac's status (reading the others' needs only the folder) |
| `share.sessionNames` | `false` | Also send each session's name and project, not only how many are in each state |

## How it works

- `<folder>/<machine id>.json` is a `RemoteStatus` (`Sources/deskdash/RemoteStatus.swift`), version 1. Everything but
  `name` and `written` is optional when read, so Macs running different versions of deskdash still see each other.
  The machine id is derived from the Mac's hardware and kept in `~/.local/state/deskdash/machine-id`, so renaming the
  Mac keeps its file.
- `build` (from 2026-12-11): the commit the Mac's deskdash was built from and that commit's date, stamped into the
  bundle by `scripts/build-widget.sh` and `scripts/build.sh` (`+` after the commit: built with changes not committed).
  The app's Other Macs list shows it, Overview marks a Mac on an older build, or one too old to say, in amber, and the
  widget's Macs page tags it "OLDER BUILD".
  `scripts/update-widget.sh` (or a double-click on `scripts/Update deskdash.command`) brings a Mac up to the newest
  `desktop-widget`: a fast-forward pull, then the build of whatever that Mac runs; it stops on changes of its own.
- Writing (`SharePublisher`, `Sources/deskdash/Share.swift`): atomically, only when something changed or the last write
  is 3 minutes old, at most once a minute, normally once in 5 minutes on battery or while locked.
  Before slowing down, the Mac keeps the next one-minute check so other devices learn the new interval
  before the old report expires. Sharing short-lived local model counts keeps the one-minute interval.
  A Mac that sleeps writes nothing until it wakes.
- Reading (`ShareReader`): the folder is listed once a minute; this Mac's own file is skipped; a file iCloud keeps only
  as a placeholder (`.<id>.json.icloud`, or a file not downloaded yet) is asked for and read on a later pass; a file
  that cannot be read is logged once and skipped. When iCloud marks a readable copy as downloaded
  but not current, deskdash requests the new version. The relay waits if either the source or the
  destination report is still downloading. The Mac keeps the previously read values and their
  original timestamps for display while waiting. A sync's conflict copy ("<id> 2.json") counts once, the newer.
  A Mac whose file could not be read on a pass, or is on its way down again, keeps what it last said, and so does
  every Mac while the folder cannot be listed (for 10 minutes): it turns to offline by its age, not by one bad pass.
- How soon a change shows: the other Mac writes at most once a minute, the sync brings the file over (seconds to a
  few minutes: iCloud's business), this Mac reads the folder once a minute, and the widgets redraw within 10 seconds
  when a Mac appears, goes or changes between online and offline (a minute on battery), within a minute for its
  numbers alone (5 on battery). Back from a pause (the screen was locked or asleep), the feeder reads the folder at
  once and redraws with what it found.
- Meters across Macs: a plan is the same whichever Mac uses it, so for a meter with the same id the newest report among
  this Mac's and the others' is shown, in this Mac's words. A meter only another Mac has is shown too, after this
  Mac's own and as that Mac words it: a Mac where an agent is never run still shows what is left of the plan, read
  by the Mac at home. Hide one in the app's Meters tab like any other. A Mac publishes only the meters it reads
  itself, never the ones it got from another Mac.
- Another Mac's agent waiting for you shows on this Mac's clock page too, in amber, and the feeder redraws within
  `urgentEvery` (10 s, a minute on battery) of the file showing it. The last report time turns grey after an
  hour.

## Automatic updates

For Macs with the script-installed services on the same iCloud account, see [Private Mac updates](mac-updates.md).
Once enrolled, they report the last update result alongside the running build in Other Macs.

## Reading activity counts

Zero means a complete scan found no matching work. When monitoring is disabled or no registry can be read, the Mac omits counts and session details. A partial scan can still show known sessions locally. It withholds the shared activity report so older readers cannot mistake a partial list for the total. Other measurements continue to update.

An optional default registry may never have been installed. Once detected during a monitoring session, its disappearance makes the scan incomplete until it returns. A missing custom registry always counts as incomplete. The Mac checks again on wake and during regular scans.
