# DeskDash product roadmap

**DeskDash** is the chosen product name for this fork of deskdash. Use this spelling across Mac, iPhone, iPad and Apple Watch. The main app displays DeskDash. The separate Mac dashboard for an external screen displays DeskDash Dock. The Mac helper apps display DeskDash Feeder and DeskDash Updates. Existing installations retain their original names until updated. The Traditional Chinese iOS listing in App Store Connect uses DeskDash. Trademark clearance and App Review remain pending.

Keep the deskdash folder name in folder pickers and instructions. Keep existing bundle identifiers, the iCloud container, update paths and upstream attribution intact during the branding change. Verify that an existing installation retains its settings, widgets and device history after upgrading.

The release goal spans all nine items. P0 is the starting point. Track implementation, test evidence, distribution and device acceptance separately. Keep personal validation data outside the repository.

## P0 — Trust and setup

1. **AI activity and usage.** Require explicit completion evidence. Distinguish a reply ending, inactivity, failure, cancellation, interruption and missing evidence. Replay duplicate and delayed records, reconcile input, cache, output and reasoning across time zones and resets, and distinguish measured counts, account limits, estimates and invoices. Compare with source reports for the same account and period before stating accuracy.
2. **Device reporting.** Separate source time, sync arrival and display refresh. Test sleep, reconnects, clock changes, delayed files, direct writes and relay. No inference of shutdown from a missing observation.
3. **Privacy.** Default to local storage and private iCloud. Audit every outbound recipient and field, including updates, logs and extensions. Keep sensitive details off shared and locked surfaces by default. Require explicit choices for external sources and describe their recipients.
4. **Install and update.** Verify first launch, migration, automatic participation after required permissions, background updates, recovery and pause. Check three independent Macs and an iPhone, including loss of a relay and a second release. Document platform limits on background reporting.

## P1 — Personalization

5. **AI tools.** Offer source selection, connection test, capability preview, rename, pause, removal, per-field sharing and alerts. Include local model providers and custom sources. Distinguish installed, loaded and generating. Show provenance and last valid samples.
6. **Visual language.** Create original icons, common typography and consistent status actions. Test contrast, accessible labels, large text, narrow screens, portrait, landscape and StandBy.
7. **Dashboards.** Provide usable defaults and blank pages. Add, duplicate, move and resize cards. Configure sources, conditions, thresholds, undo, defaults and local overrides. Share content and ordering with layouts per device and orientation.

## P2 — Everyday use

8. **Presets and reminders.** Cover focus, AI work, device maintenance, travel, bedside, finance and custom tracking. Test opt-in reminders, deduplication, deep links and lock-screen redaction. Verify permissions and energy impact.

## P3 — Reach and release

9. **More devices and production readiness.** Validate iPad and Apple Watch support, compatibility, accessibility, privacy disclosures, recovery and distribution. Record internal testing, owner submission and public availability independently. App review submission and certificate changes remain with the owner.

## Acceptance record

Keep all nine rows open until their remaining checks have evidence. A simulator run covers only the tested layout and inputs. A release requires separate evidence from the distribution channel and installed devices.

| Item | Implemented or exercised locally | Remaining acceptance work |
| --- | --- | --- |
| 1 | Synthetic lifecycle hook through registry and alert tracker, including tied reports across polls. Replay tests for streams, partial writes, duplicate events, archive recovery, unreadable folders and calendar boundaries. Read-only usage audit and [daily provider comparison](../README.md#compare-daily-usage-with-a-provider-report) with synthetic exports. | Reconcile against opt-in provider totals for matching accounts, scopes and dates. Check state transitions against observed jobs. |
| 2 | Source age, clock skew, delayed reads, wake, relay and offline per-Mac visibility merge tests. | Use the [paired release check](mac-updates.md#check-a-paired-release) to compare three independent writers with phone receipts during sleep, reconnect and loss of the relay. |
| 3 | Data selection, bounded file reads, redaction and isolated probe tests. | Verify recipients and fields on installed builds with consent off and on, including locked screens. |
| 4 | Enrollment and delayed delivery retries, staged image integrity and cache preservation tests, recovery and fresh running-build comparisons against bounded receipts. Publisher rejection simulated in staging tests. Two synthetic releases and competing local publishers tested against an isolated index. | Exercise first install, migration, pause, rollback and two successive private releases on the fleet. |
| 5 | Source controls, local probes and selective aggregate sharing. | Verify capabilities, revocation and stale samples against supported local and custom providers. |
| 6 | Shared typography, report symbols and two-orientation previews. | Check VoiceOver, larger text, contrast and actual StandBy on hardware. |
| 7 | Board editor, duplication, conditional cards, thresholds, layout overrides and undo. Synthetic Mac reconnect, independent portrait and landscape edits, all six delivery orders for three offline editors, reset and older settings files. | Check disconnected simultaneous edits, reset and persistence after upgrade across devices. |
| 8 | Seven presets, foreground crossings, redacted notifications and route tests. | Verify system delivery, deep links, lock-screen previews and energy use on devices. |
| 9 | iPad layouts, paired iPhone and Watch simulator delivery, hidden-device clearing and restoration, unsigned three-target archive. | Test on hardware, verify distribution and disclosures, then record owner review and availability. |

### Watch preview

Run `sh scripts/preview-watch.sh` to build a simulator-only app in `.build/watch-preview/Overview.app`. Install it on a watchOS simulator with `xcrun simctl install <UDID> .build/watch-preview/Overview.app` and launch `example.deskdash.watchpreview`. The sample contains three fictional reports. The overview recalculates age each minute using the same thresholds as the Mac and phone. The paired payload includes only report dates and optional reporting intervals. It omits names, IDs, tasks and measurements. This standalone sample bypasses pairing. The [companion](iphone.md#paired-apple-watch) embedded in the TestFlight archive receives replacement snapshots from its paired iPhone.
