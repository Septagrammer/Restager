# Restager

Native macOS menubar app for window movement and automatic app placement:

1. **Drag-undock fullscreen.** Grab empty chrome at the top of a fullscreen-or-maximized window, drag toward another display, release. A center drop verifies placement on that display before entering fullscreen; an edge drop leaves a half-screen tile. If the app repeatedly returns fullscreen to the source display, Restager attempts a verified normal window on the destination and reports the fallback.
2. **Automatic window layout.** A sole landscape external monitor receives Slack, Binge and IntelliJ IDEA, regardless of model or size. With exactly two externals, one portrait and one landscape, Slack goes to portrait and Binge/IDEA to landscape regardless of size/model. Otherwise Slack uses the leftmost portrait external; Binge and IDEA use a 27-inch external. A sole portrait MSI MP223 E2 receives Slack and Binge, leaving IDEA in place. The menu toggle persists across launches. No window layouts are saved.
3. **Known MSI side-display correction.** Reconcile one or both of the owner's MSI MP223 E2 monitors relative to the G273Q, with separate rotation and origin phases. The verified new-Mac left-screen UUID is included: left uses 90 degrees, touching the G273Q's left edge at Y -215; right uses 270 degrees, touching its right edge at Y -228. Positions use the anchor's current origin and the side's actual logical width. A single side requires unambiguous identity; the MacBook and G273Q are never direct correction targets. This is an explicitly scoped hardware rule, not arbitrary saved-arrangement replay. Restager never starts or stops DisplayLink Manager.
4. **External displays.** Use `External displays > Use MacBook screen only` to disconnect all identified external screens from the desktop, or `Enable all external displays` to reconnect them. This is not a black overlay or DDC standby. An open lid and an active, non-mirrored built-in screen are required before disconnecting.

The menu also includes Keep Awake, Keyboard cleaning mode and Launch at Login.

### Home / Work

Choose `Mode > Home` to request normal quit of IntelliJ IDEA (including EAP/Community), JetBrains Toolbox and Slack. Choose `Work` to launch missing apps, reusing the IDEA installation observed before Home where available. Other JetBrains IDEs and the JetBrains daemon are not targets. Apps retain their own save/confirmation dialogs; Restager never forces termination.

The menu reflects actual processes: Home when none are running, Work when all three are running, Mixed otherwise. Mixed is a status, not a third action. Starting Restager or opening the menu only observes state; no mode is persisted or automatically enforced. While switching, both mode actions are disabled. Completion requires one second of observed stable process state within 30 seconds, not only successful quit/open requests. Polling continues while the menu is open. Failure retains the actual state and a retry message; partially opened/closed apps are not rolled back. Resolve dialogs or missing installations, then select the desired mode again. Late launch callbacks cannot change a newer operation.

Verification, 2026-10-29: 162/162 tests passed, including 11 Home/Work state-machine tests. A read-only production probe reports Work and resolves the installed IDEA EAP, Toolbox and Slack paths. Universal build installed from `release.2Hq8Ra`; backup `/Applications/.restager-install.dYpqbk/Previous-Restager.app`. Both architecture signatures verify and installed/release CDHashes match. Actual Home/Work switching and save dialogs were not exercised; no target apps were closed during delivery.

The routine active/disabled status row and its separator are hidden. Accessibility requests, drag-start failures and temporary action feedback can still appear; expiry restores the current visibility without reviving an old status row.

Menu-status delivery, 2026-10-29: 147/147 tests pass, including visibility/flash expiry and permission transitions. Universal build installed and running from `release.6zHIRe`; backup `/Applications/.restager-install.TF6g6Y/Previous-Restager.app`. Both architecture signatures verify and installed/release CDHashes match. Live menu inspection was not performed.

### External display switching

2026-09-23 fix: an offline/inactive external slot without UUID can retain vendor/model (observed G273Q ID 2). Requiring zero metadata incorrectly blocked the whole submenu. The native classifier now omits such unidentified slots regardless of retained metadata, while keeping live unknown identities fail-closed. Raw-property fixtures reproduce the failure through `NativeDisplayConnectionTransport` and the production driver, including another vendor, a slot becoming online, and a pending target losing identity. 154/154 tests passed; a read-only probe on the reported Mac now resolves the built-in and active external display without the ID 2 error. This is inventory verification, not a physical off/on test.

The fix was built for arm64/x86_64 and installed through `bash install.sh`; authoritative release `~/Library/Application Support/Restager/Releases/release.31ceog/dist`, previous app `/Applications/.restager-install.3brQxn/Previous-Restager.app`. The installed app and release passed all-architecture signature verification.

`ExternalDisplays.swift` uses runtime-resolved `SLSGetDisplayList` and `SLSConfigureDisplayEnabled`, in a single session-only Core Graphics transaction. It includes identified software-disabled displays in the inventory, rejects ambiguous identities and omits unidentified, non-built-in WindowServer slots only when both offline and inactive. Such slots can retain vendor/model metadata; it does not establish a usable identity. Unknown online, active or built-in displays still block writes. Only identified external display IDs are targets; the built-in display is never written. An enable does not require the lid to be open. If a pending target loses its UUID, it remains unconfirmed rather than being counted as switched successfully.

Every write rechecks the inventory and the open built-in-screen guard. Acknowledgement is not completion: all target identities must reach the requested state for one second, within a 20-second deadline. An unconfirmed disable attempts to re-enable only the originally enabled external targets, again checking the result. Partial/failed recovery stays visible and blocks automatic layout replay. Enabling never rolls back by disabling a screen.

Auto-correction/window replay is suspended while switching and while this process owns a laptop-only state. A verified enable starts the usual display-settle flow again. Existing window profiles are not overwritten. Drag/drop and keyboard cleaning stop before switching; menu Quit wait until switching finishes. While the process is running, loss of the usable built-in screen after a successful disable requests an enable. New monitors are not automatically disabled.

This uses private APIs, not a guaranteed capability of every macOS/driver combination. DisplayLink Manager is never stopped. macOS drops a disabled display's UUID, so Restager remembers the displays it disabled by display ID and vendor/model/serial until the next reboot, including across a Restager restart. If a display disappears entirely or ignores the enable command, reconnect its cable; Restager reports the missing/unconfirmed screen rather than claiming success. Quitting after a completed switch does not restore displays; reopen Restager to enable them. Session-only configuration is not saved as a permanent disabled layout and ends at logout, unless another display manager overwrites the session configuration. No arbitrary arrangement or fullscreen-window restoration is promised; macOS handles displacement and the MSI correction/automatic app placement flow runs after a successful enable.

Implementation references: [displaytoggle's full display inventory](https://github.com/calvincchan/displaytoggle/blob/main/Sources/displaytoggle/DisplayManager.swift), [displayplacer's enable/reconnect limitations](https://github.com/jakehilborn/displayplacer#notes). Read-only verification on 2026-09-22 found both private symbols on macOS 26.6.2, an open/active MacBook screen, one identified MSI external screen, and three vacant WindowServer slots. Real off/on, multi-monitor DisplayLink recovery and arrangement retention still require physical validation; unit tests do not switch real displays.

Verification: 150/150 tests passed on 2026-09-22, including 15 display-switching tests using the production driver with a raw transport double. `bash install.sh` built both architectures, verified the DMG/app, installed and launched the new version. Release: `~/Library/Application Support/Restager/Releases/release.PlDT4o/dist`; previous app: `/Applications/.restager-install.AChWD1/Previous-Restager.app`. All-architecture signature verification passed again on 2026-09-23 with system trust-store access (the restricted sandbox reported `CSSMERR_TP_NOT_TRUSTED`). UI inspection timed out; no real display-toggle operation was performed during verification.

Delivery recheck, 2026-09-23: 150/150 tests and a fresh universal build passed. New authoritative release: `~/Library/Application Support/Restager/Releases/release.SXQWg9/dist`. The already-running installed `88476b7` build matches it (arm64 CDHash `9c4824075cf0efbda1fd624492a22f44e9f148e0`, x86_64 `e931e9973b4958620e01d95e9b1ca6798b557bfd`), so reinstall/restart was unnecessary. During verification the repository pointer appeared under the conflict name `dist 2`; its exact target was verified and the link renamed back to `dist` without deleting artifacts. The external release and app stayed valid. If iCloud renames the pointer again, inspect its target and use the authoritative release for verification; do not assume a successful build keeps the iCloud pointer stable. The current log contained no external-display-toggle events, so physical off/on remains unverified.

## Stack

- Swift 6 + AppKit (LSUIElement menubar, no dock icon)
- `CGEventTap` for global mouse drag detection
- `AXUIElement` (Accessibility) to find, read, and reposition windows
- `NSApplication.didChangeScreenParametersNotification` for display reconfig events
- Universal binary (arm64 + x86_64), Apple Development signed when the configured certificate is available, otherwise ad-hoc
- SwiftPM API minimum macOS 14; asset build targets macOS 26. Cross-Space behavior uses private SkyLight APIs and requires validation on the actual macOS/driver setup

## Code layout

`~/PersonalProjects/Restager/`

| File | Purpose |
|---|---|
| `Package.swift` | SwiftPM manifest, no external dependencies |
| `Sources/Restager/AppDelegate.swift` | `@main`, orchestrates services, polls for Accessibility |
| `Sources/Restager/MenuBar.swift` | Status, display list, automatic layout, utility toggles, login item and quit |
| `Sources/Restager/Permissions.swift` | `AXIsProcessTrusted` + system Accessibility consent prompt |
| `Sources/Restager/WindowFinder.swift` | AX window lookup plus fail-closed drag-hit classification for tabs, controls, and empty window chrome |
| `Sources/Restager/WindowEnum.swift` | Enumerate every standard window on the system (used by layouts) |
| `Sources/Restager/DragWatcher.swift` | CGEventTap state machine for drag-undock-snap |
| `Sources/Restager/WindowDropPlacement.swift` / `AXWindowDropDriver.swift` | Shared, cancellable placement with bounded, typed AX read-back of position, size, fullscreen and actual destination display |
| `Sources/Restager/DragCandidateResolver.swift` / `WindowDragFollow.swift` | Same-display candidate acceptance across all lookups; safe screenshot-unavailable live-follow |
| `Sources/Restager/AutomaticWindowLayout.swift` | Fixed Slack/Binge/IDEA routing, persistent opt-out, cancellable verified placement |
| `Sources/Restager/DisplayWatcher.swift` | Screen-change observer, MSI side-display correction, window restore |
| `Sources/Restager/SideDisplayLayout.swift` / `DisplayConfigurator.swift` | Known MSI identity, rotation and origin correction for one or both sides |
| `Sources/Restager/KeepAwake.swift` / `KeyboardClean.swift` / `LaunchAtLogin.swift` | Optional utilities and system login-item registration |
| `Sources/Restager/Info.plist` | LSUIElement, bundle id |
| `build.sh` / `install.sh` | Universal build + signing + DMG; canonical local installation |

## Automatic window layout

The rules run at startup, after display changes settle and when Slack, Binge or IDEA launches. Existing MSI correction and external-display switching guards run first. Minimized windows, dialogs and unverified nonstandard windows are left alone; apps are not launched. Apps match bundle identifiers, including IDEA Community and the installed IDEA EAP, rather than window titles.

Ready/ordinary topologies now use two seconds of quiet even when DisplayLink Manager is running. The shared side-display planner chooses the delay without native writes, identity learning or retry-budget changes. DisplayLink setups needing correction, post-mutation verification and unresolved failures retain the conservative 15-second wait. If correction becomes necessary during a fast wait, reconciliation defers without mutating displays and schedules a conservative pass. A newly arriving monitor still cancels/replans window placement, so late DisplayLink arrivals can cause a later rearrangement. Native-only correction keeps its existing two-second phases; fullscreen placement timings are unchanged.

Timing verification, 2026-11-02: the old live trace waited 15s (13:59:59.218 to 14:00:14.218), then completed Binge and Slack moves in about 6.2s. New installed startup scheduled at 14:11:02.045 and reconciled at 14:11:04.046 (2.001s). This verifies the scheduling improvement, not a fresh full reconnect benchmark. 173/173 tests passed, including six production-timer/readiness regressions. Universal release `release.RE3GiC` is installed; backup `/Applications/.restager-install.UVPyto/Previous-Restager.app` retained. Both architecture signatures and installed/release hashes verify. macOS is the only OS target; native tests/trace ran on arm64, x86_64 built without an Intel-device runtime check.

With no external display, startup and display-change reconciliation stay silent: no placement, missing-layout warning or routine display-status HUD. Errors with connected external displays are still reported.

Laptop-only notification fix verified on 2026-10-29: 145/145 tests passed, including the production watcher startup/repeated-event/disconnect regression and preservation of external-monitor errors. Universal build installed from `release.917VZY`; previous app retained at `/Applications/.restager-install.WQuAPM/Previous-Restager.app`. A physical monitor disconnect was not performed during verification.

A single landscape external takes priority for all three apps, including unknown-size and non-MSI monitors. A mixed portrait/landscape pair uses orientation alone, even if the portrait is 27 inches and the landscape is smaller. For other topologies, the 27-inch role uses Core Graphics physical dimensions (26-28 inches); portrait uses live bounds. The owner's single portrait MP223 E2 role uses EDID vendor 13929 / model 12473, not a guessed 24-inch diagonal: these screens report about 21.4-21.6 inches. Multiple portraits select the leftmost; multiple 27-inch displays also select the leftmost. The built-in screen and mirrored screens are excluded.

Mixed-pair verification, 2026-10-29: 151/151 tests passed, including orientation priority with different sizes/models/order and the production three-app queue. Universal build installed from `release.ZW9r7w`; previous app retained at `/Applications/.restager-install.GdnRYh/Previous-Restager.app`. Real movement with a mixed pair remains unverified.

Single-monitor correction, 2026-10-29: the reported live MP223 E2 is landscape, 1920x1080, vendor 13929 / model 12473, reporting 21.4 inches. The owner's clarified rule routes all three apps to any sole landscape external screen. IDEA EAP (`com.jetbrains.intellij-EAP`) is also recognized. 149/149 tests passed, including the reported geometry, an unrelated manufacturer's equivalent monitor, either MP223 identity, unknown diagonal and the production three-app queue. Universal build installed from `release.DyvKrJ`; backup `/Applications/.restager-install.sUZzgz/Previous-Restager.app`. Both architecture signatures verify and installed/release CDHashes match. Current reconnect reconciliation completed without an error; a new physical transfer was not logged.

Only windows currently off their target are moved. Normal windows retain their size where it fits, capped at 90% of the destination and centered; fullscreen windows retain fullscreen through the existing verified placement coordinator. Moves run sequentially with a separate deadline per window. Disable, topology/identity changes and a manual mouse drag cancel pending work. Failures are reported rather than counted as completed.

Window discovery, 2026-10-30: the live Slack provider returned empty `AXWindows` despite an existing focused window, then reported its ordinary window as `AXUnknown`. Discovery now consults fresh `AXFocusedWindow` only for empty/unsupported/no-value lists; failed or malformed lists still fail closed. Windows must belong to the enumerated application. Standard windows remain eligible; `AXUnknown` additionally requires explicit main=true and modal=false before bounded geometry/fullscreen validation. Dialogs/popups are not promoted. Five raw-AX regressions cover both ordinary and unknown main windows, empty/missing/failed sources, invalid focused payloads and main/modal evidence. 167/167 tests passed. A read-only probe through production helpers finds the current Slack window and verifies its owner; it was already on the target, so a new reconnect transfer remains unverified. Universal release `release.MM5UgM` is installed; previous app `/Applications/.restager-install.fLPGUo/Previous-Restager.app` retained. Both architecture signatures and installed/release hashes verify. This is a macOS-only product: arm64 and x86_64 use the same AppKit path and both built; native read-only checks ran on the current arm64 Mac, not an Intel device.

The only new persisted setting is `AutomaticWindowLayout.enabled` (defaults on). Previous window-profile code, menu and save/restore hotkeys were removed. Existing JSON under `~/Library/Application Support/Restager/layouts/` and `display-setups/` is left untouched and no longer consumed. Learned MSI identities remain under `SideDisplayIdentity.v1`.

Verification, 2026-10-29: 144/144 tests passed, including 13 automatic-layout policy/production-queue tests. Universal build and canonical installation passed; installed app signature verified for both architectures. Release `~/Library/Application Support/Restager/Releases/release.2EsxKS/dist`, previous app `/Applications/.restager-install.9CeR2E/Previous-Restager.app`. Startup observed the built-in, G273Q and one portrait MP223 E2 and completed the settle callback without a preparation error; no actual transfer was logged. Slack and Binge were running, IDEA was not. Physical transfer and the single-24-inch setup remain unverified.

## Build

```sh
cd "$HOME/PersonalProjects/Restager"
swift test
bash build.sh
```

Outputs:

- `dist/Restager.app` - universal `.app`
- `dist/Restager-0.1.0.dmg` - drag-to-Applications installer

## Install

Use `bash install.sh` for local development installs, not a manual bundle copy. `build.sh` prints this canonical install command.

`install.sh` rebuilds inputs (including assets/config), copies, cleans, signs and verifies a candidate plus the previous app before stopping the exact installed executable. It switches bundles only after those checks, then verifies and launches the replacement. A failed switch/verification/launch restores the previous bundle when the replacement can be stopped safely. Backups remain under `/Applications/.restager-install.*/Previous-Restager.app`; recovery paths are printed on failure. If stopping or rollback fails, the script reports the error and retains recovery files instead of claiming success. Development-certificate installs preserve the Accessibility grant; ad-hoc installs reset it and require consent again. A TCC change cannot be undone by restoring the bundle.

The menu icon is two overlapping window outlines. On first launch, grant Accessibility using the system consent prompt or the `Click to grant Accessibility...` menu row. Permission is polled once per second. Screen Recording is needed for the screenshot preview; failed capture uses legacy live-follow instead.

`build.sh` assembles/signs in `~/Library/Application Support/Restager/Releases/release.*/dist`, verifies both architectures and the DMG, then publishes the repository's `dist` as a symlink to that authoritative local release. It never copies the signed bundle back into iCloud, which was observed to reattach forbidden FinderInfo even immediately after cleanup. Prior dist directories/links are retained under `.build/restager-release.*/Previous-dist`; old local releases are retained too. These machine-local artifacts must be rebuilt on another host. `RESTAGER_RELEASES_DIR` may select another non-iCloud directory; tests always use an isolated temporary override.

Build/install locks refuse concurrent writers; after a crashed process, confirm no owner remains before removing its empty lock directory. Recheck `codesign --verify --strict --all-architectures` at delivery. Test fixtures exercise copied production scripts with mock native commands and isolated app paths, never `/Applications`.

## Controls

Toggle `Automatic window layout` in the menu. The old Ctrl+Alt+S/R profile hotkeys are no longer registered.

## Migrating from Hammerspoon

Disable any old Hammerspoon window-layout watcher to avoid concurrent window moves. Old JSON can remain as recovery data, but Restager no longer imports or applies it.

## Behavior matrix

| Trigger | Result |
|---|---|
| Mouse-down on confirmed empty chrome in the top 50 px of a fullscreen/zoomed window + vertical-dominant drag >= 70 px | Show preview while the real window stays on the source; on release, verify destination placement and fullscreen or half-tile. Legacy live-follow can exit fullscreen during the drag. Tabs and controls retain native dragging |
| Startup / `didChangeScreenParametersNotification` | Ready/ordinary setups wait 2s quiet. DisplayLink correction, post-mutation verification and unresolved failures retain 15s; a fast pass cannot mutate newly unsettled displays. Apply app rules only after correct/not-applicable verification |
| Keep Awake / Keyboard cleaning mode | Require both sleep assertions; partial cleanup stays visible and retryable / verified keyboard tap with Stop, Esc held 3s, or display-reconfiguration exit |
| Launch at Login | Show enabled, disabled, approval-needed or unavailable state; a pending registration can be cancelled |

## Known limits / TODOs

- Fullscreen transitions are asynchronous. Placement waits for observed stable geometry and display identity, with bounded retries. If a request leaves the window unchanged on the verified target, retry after 0.3s of fresh windowed observations, retaining a second retry at 1s for slower apps. Retries are at least 0.3s apart, at most two per cycle (six fullscreen-on writes across two cycles). Geometry changes, fullscreen progress or unreadable state suppress retries. Ordinary clicks do not cancel completion; a new drag, replacement drop, or disabling drag-undock cancels pending placement.
- The temporary 80% rectangle is a placement hint for fullscreen, not a required result. Once a window fits entirely on the destination, Restager stops rewriting it and waits for its actual geometry to settle, including app-constrained sizes. Half-screen tiles still require the requested position and size. Fullscreen retries use the verified actual staging frame, not the original hint.
- A busy-window AX messaging failure is unknown state, not immediate drop failure. Reads retry with 250ms backoff, without window writes until fresh state returns. The observation gap resets stability and pauses the phase clock, never the overall 18s deadline. Each drop-window AX message has a 150ms timeout; invalid windows and unsupported attributes still fail immediately.
- Detection can use a maximized-frame heuristic, but final drop still requires readable `AXFullScreen` and geometry attributes. Unsupported AX windows fail rather than silently claiming completion.
- MSI roles use strict UUID, physical-serial, learned-CG-serial and ordinal tiers. Conflicts block weaker fallback; identity is learned only from verified final geometry. Left placement subtracts actual logical width, not a fixed 1080, preserving adjacency at other scales. Two rotation and two origin attempts are allowed per correction session; verified layout or absent hardware scope resets the budget. UUID churn and self-generated notifications do not reset it. WindowServer may indirectly reposition non-target displays even though Restager never directly writes the Mac or anchor. Cursor routing still needs physical verification.
- Screenshot-unavailable live-follow uses the same bounded AX adapter and never writes geometry from unreadable or still-fullscreen state. Production no longer applies SpaceMover window tags. Candidate fallbacks must belong to the clicked display.
- Drag-undock starts requested on and Keep Awake starts off at every launch. Failed tap startup is visible, not active. Keep Awake is on only with both assertions, and a failed cleanup is shown as mixed state. Status-flash expiry cannot overwrite a newer message or persistent status.
- No "re-fullscreen on destination" toggle after drag-undock.

Full audit verification, 2026-09-09 23:17: `swift test` passed 135/135, including 13 production-script tests and six raw AX tree-scanner tests. `bash build.sh` passed both architectures, app signing/all-architecture verification and DMG verification. The authoritative release is `~/Library/Application Support/Restager/Releases/release.B6wWs4/dist`; prior dist was retained under `.build/restager-release.2uATi4/Previous-dist`. Shell syntax, diff and source-secret scans passed. The existing `CGWindowListCreateImage` deprecation warning remains.

Delivery verification, 2026-09-09 23:47: 135/135 tests passed again. Five focused implementation commits through `ba319e5` are installed via `bash install.sh`, PID 64676. Release `~/Library/Application Support/Restager/Releases/release.w2AjF2/dist` and installed app pass both-architecture signature verification with identical per-architecture CDHash. Previous app is retained at `/Applications/.restager-install.9FYiKG/Previous-Restager.app`; Accessibility TCC was not reset. `dist` is ignored as either a directory or symlink, so machine-local release paths cannot accidentally enter the commit.

The early/fullscreen retry timing is unchanged. Startup observed only Built-in Retina Display, no G273Q anchor and no matching saved profile; no side-display correction or window replay occurred. Actual perceived latency, IDEA auto-fullscreen, Chrome/Obsidian native tab gestures, keyboard filtering/login approval and a genuinely bad DisplayLink reconnect/cursor crossing remain manual checks. XCTest writes synthetic traces to the current diagnostic log; those are not production hardware evidence.
