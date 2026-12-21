---
name: android-phone-control
description: "Set up and drive a dedicated Android phone as an agent-controlled device from a host computer over adb: host tools, phone apps, the exact settings checklist (developer options, USB debugging, stay-awake, screen timeout, battery-protection charge cap), carrier/OEM bloat cleanup via pm disable-user, and the proven control patterns — serial-safe targeting, uiautomator dump → bounds → tap-center, ADBKeyboard base64 text entry, foreground verification, and a single-driver lock so parallel agents never fight over one phone. Use when asked to control an Android phone, automate an app on a real device, set up a phone for agent use, reconnect a test phone, or hand a phone-automation setup to another agent."
compatibility: "Requires adb (Android platform-tools) on the host; optional scrcpy for streaming/virtual displays. Reference build verified live on a Samsung Galaxy A16 5G-class phone (Android 16, API 36) attached to a macOS host; paths and setting names are Samsung One UI — equivalents on other OEMs are noted where they differ."
license: MIT
allowed-tools: Bash
metadata:
  openclaw:
    requires:
      bins:
        - adb
---

# Android phone control — a dedicated phone as an agent-driven device

## 1. What this is

One physical Android phone, plugged into an always-on host computer,
driven entirely over **adb** by an agent. The phone is a *device*, not
someone's daily driver: it stays awake, stays plugged in, runs a small
set of target apps, and exists so automations that need a real app on a
real device (social apps, messaging apps, anything that refuses
emulators or web sessions) have a stable surface to work on.

The control loop is always the same three beats:

1. **Observe** — screenshot (`exec-out screencap`) or UI tree
   (`uiautomator dump`). Never act on a remembered screen.
2. **Act** — one input at a time: a tap computed from the *current*
   dump's bounds, a swipe, a keyevent, or a text broadcast.
3. **Re-observe** — read the result back. A command exiting 0 proves the
   input was *delivered*, not that it had the intended *effect*; the
   read-back is the proof.

Two hard rules shape everything below:

- **Target by serial, always.** The host may see other adb endpoints (a
  TV, an emulator, a stray network device). Every command carries
  `-s <device-serial>`; a bare `adb shell …` either errors or, worse,
  drives the wrong device.
- **One driver at a time.** A phone has one screen. Parallel agents
  driving it simultaneously change each other's screens mid-flow. All
  work goes through the single-driver lock in §6.

## 2. Host tools to install

| Tool | Why | Install |
|---|---|---|
| Android platform-tools (`adb`) | The entire control channel | macOS: `brew install android-platform-tools` · Linux: your distro's `android-tools` or Google's platform-tools zip |
| `scrcpy` (optional) | Live mirroring, hardware-level (UHID) input for apps that reject injected events, and *virtual displays* — an isolated second screen on the phone so a session's apps don't disturb the main display | `brew install scrcpy` |
| A wrapper CLI (concept) | Raw adb procedures are long and error-prone; the reference setup wraps each app's proven flows (open, read, compose, verify) in a small deterministic CLI whose commands verify pre-state and post-state and fail closed with typed exit codes. Build one per target app once its manual flow is proven; until then, run the raw procedures inside the lock (§6) | your own code, stdlib-only is fine |

Everything runs **on the host the phone is plugged into**. From anywhere
else, wrap commands in ssh to that host. Two shell traps from the field:

- On a zsh host, never store `adb -s <serial>` in a variable and expand
  it unquoted — zsh does not word-split, so it tries to execute a file
  literally named `adb -s …`. Use a shell **function**:
  ```bash
  S=<device-serial>
  adbs() { adb -s "$S" "$@"; }
  adbs shell echo alive    # positive control before any real work
  ```
- In a script fed to a remote shell (e.g. `ssh host 'bash -s'`), every
  `adb shell …` call **consumes the script's stdin** and silently eats
  the remaining commands. Redirect each call: `adbs() { adb -s "$S" "$@" < /dev/null; }`.

## 3. Phone apps to install

- **ADBKeyboard** (`com.android.adbkeyboard`, open source —
  `senzhk/ADBKeyBoard`) — the reliable text-entry channel (§6). On
  modern Android (16+), use a current build (the reference phone runs
  the v2.5-dev asset). **The install cannot be completed by the agent
  alone:** Play Protect intercepts the adb install with an "Unsafe app
  blocked" dialog; the `--bypass-low-target-sdk-block` flag does not
  bypass it. The human taps *More details → Install anyway* and passes
  the biometric/PIN check on the phone (~10 seconds) — an agent never
  enters the device PIN and never taps a credential prompt. Stage the
  install only when the human is at the phone: a streamed install left
  sitting at the dialog dies with `INSTALL_FAILED_VERIFICATION_FAILURE`;
  relaunching the install refocuses the dialog.
- **A normal keyboard you like** (the reference phone uses the
  open-source HeliBoard) — this stays the *default* IME. ADBKeyboard is
  enabled but only switched to during scripted text entry, then the
  default is restored (§6).
- **Your target apps** — installed from the Play Store on the device,
  signed in once by the human. Nothing about the control lane needs
  sideloaded target apps.

No accessibility service is needed or used — control is entirely
adb/uiautomator. (Verified on the reference phone: zero accessibility
services enabled.)

## 4. Phone settings checklist

Menu paths are Samsung One UI (Android 16); the adb column is the
ground truth — verify by reading back, not by trusting the tap.

| Setting | Menu path | adb equivalent / verify |
|---|---|---|
| Developer options ON | Settings → About phone → Software information → tap **Build number** 7× | `settings get global development_settings_enabled` → `1` |
| USB debugging ON | Settings → Developer options → **USB debugging** | `settings get global adb_enabled` → `1` |
| Stay awake while plugged in | Settings → Developer options → **Stay awake** | `settings put global stay_on_while_plugged_in 7` (7 = AC+USB+wireless; Samsung reads back `15` = all sources incl. dock — both mean "never sleep on power"). Also `svc power stayon true`. Verify: `dumpsys power \| grep mStayOn` → `mStayOn=true` while powered |
| Screen timeout 30 min | Settings → Display → **Screen timeout** → 30 minutes | `settings put system screen_off_timeout 1800000`; verify the get returns `1800000` |
| Battery protection — Maximum (80% cap) | Settings → Battery → **Battery protection** → **Maximum** | The phone lives on a charger 24/7; the 80% cap is what keeps the battery from cooking. Verify in `dumpsys battery`: protection mode on, threshold `80`; charge level hovers 78–80% |
| Target-app notifications OFF at OS level | Settings → Notifications → App notifications → per app | Keeps notification shade interruptions out of automated flows. In-app notification preferences are a separate gate — answer those in the app |
| Wireless debugging | Settings → Developer options → **Wireless debugging** | Optional second transport. Ports rotate per session; rediscover, never guess (§7). The reference phone runs USB-only with this OFF |

First connection: plug the phone **directly into the host** (not a wall
brick, not a charge-only hub path — see §7), and have the human tap
**Always allow → Allow** on the "Allow USB debugging?" prompt; it times
out fast.

A factory reset wipes all of this — the settings, the debugging
authorizations, the pairings. Re-run the whole checklist and treat
pairing as a fresh first-time setup.

## 5. Cleanup — disabling carrier/OEM bloat

A prepaid/carrier phone ships with diagnostics agents, duplicate stock
apps, and carrier add-ons. Don't uninstall system packages — **disable
them for the user**, which is reversible and survives reboots:

```bash
adbs shell pm disable-user --user 0 <package>
adbs shell pm list packages -d          # list everything currently disabled
adbs shell pm enable <package>          # undo, if something turns out to matter
```

Find package names before touching anything (`pm list packages | grep
<substr>`) — never guess one. Disable in small batches and re-verify the
phone still behaves; if a target app breaks, re-enable the last batch.

The reference phone's disabled list, captured live with
`pm list packages -d` (9 packages — Samsung/carrier layer plus duplicate
Google apps replaced by other defaults):

| Package | What it is |
|---|---|
| `com.sec.android.diagmonagent` | Samsung diagnostics/monitoring agent |
| `com.sec.android.emergencylauncher` | Samsung emergency-mode launcher |
| `com.samsung.vvm` | Samsung/carrier visual voicemail |
| `com.samsung.android.knox.zt.framework` | Knox zero-trust framework component |
| `com.google.android.gms.supervision` | Google Family Link supervision |
| `com.google.android.gm` | Gmail (another mail client is used instead) |
| `com.google.android.dialer` | Google Phone (stock dialer kept) |
| `com.google.android.contacts` | Google Contacts (stock contacts kept) |
| `app.grapheneos.camera` | A third-party camera app, installed then retired |

Your phone's list will differ — the method is the deliverable, and
`pm list packages -d` is how you prove what *your* cleanup actually did.

## 6. Control patterns

### Targeting and reading the screen

```bash
adbs shell uiautomator dump /sdcard/ui.xml     # element tree
adbs shell cat /sdcard/ui.xml                  # nodes carry bounds="[x1,y1][x2,y2]"
adbs shell input tap <cx> <cy>                 # tap the CENTER of the bounds
adbs exec-out screencap -p > /tmp/screen.png   # screenshot without waking anything
```

- **Anchor on the hierarchy, never on saved pixel coordinates.** UIs
  shift between app versions; bounds from the *current* dump don't.
- **Stale dumps are real:** uiautomator can silently return an old file.
  Dump to a *unique* remote path each time, delete it first, and
  validate that the parsed tree's package is the app you expect before
  trusting a single node.
- **Verify the foreground before acting.** Read the current focus /
  foreground package and assert it is the target app immediately before
  each input batch and again after — a stray tap can escape into
  another app. If the target app isn't foreground, bring it forward
  with an explicit intent and wait for it to render:
  `am start -n <package>/<main-activity>`.
- **Deep links:** fire VIEW intents with the **explicit component**
  (`am start -a android.intent.action.VIEW -d "<url>" -n <package>/<activity>`).
  A bare VIEW intent can be stolen by the browser.
- **Safe tap area:** on Samsung's 3-button nav layout the bottom ~100px
  is the nav bar — clamp tap points above it, and scroll off-screen
  elements into view before tapping.
- **Wake/lock state, proven not assumed:** unlocked-and-usable =
  `dumpsys power` shows `mWakefulness=Awake` AND keyguard `showing=false`
  (`dumpsys window policy`) AND `deviceLocked=0` (`dumpsys trust`).
  `KEYCODE_WAKEUP` wakes the screen but does **not** unlock a secured
  lockscreen — only the human unlocks. An asleep phone returns black
  screenshots; wake first, then re-check.

### Swipes and scrolling inventories

- `input swipe x1 y1 x2 y2 <ms>`: 250–400 ms reads as a scroll, <100 ms
  as a fling, >500 ms as a long-press.
- To inventory a long list (a message list, a feed), scroll in **small
  steps — about a quarter of the screen height (~600px on a 1080×2340
  display)** — dumping after each step and merging items keyed by a
  stable ID. Big swipes (~1200px) silently drop the middle items.

### Text entry — the failure ladder

1. **Plain ASCII:** `adbs shell input text '<text>'` — spaces must be
   `%s`, and the argument passes through the phone's shell, so
   `$ & ; ' "` misbehave. Fine for short simple strings.
2. **Anything real (symbols, Unicode, emoji, exact wording that
   matters): ADBKeyboard base64 broadcast** — character-exact, proven
   with mixed Unicode + emoji read back verbatim from the dump:
   ```bash
   # Read the current default IME BEFORE switching — you must restore it:
   adbs shell settings get secure default_input_method
   adbs shell ime enable com.android.adbkeyboard/.AdbIME
   adbs shell ime set com.android.adbkeyboard/.AdbIME
   # Tap the target field AFTER switching IME, so the field binds to
   # the new keyboard — then CLEAR before typing (existing text is kept
   # and your text would append):
   adbs shell am broadcast -a ADB_CLEAR_TEXT
   adbs shell am broadcast -a ADB_INPUT_B64 --es msg "$(printf %s '<text>' | base64 | tr -d '\n')"
   # Read the field back from a fresh dump; compare character-for-character.
   adbs shell ime set <previous-ime>        # restore the human's keyboard
   ```
   Use the **B64** broadcast, not `ADB_INPUT_TEXT --es msg`: the plain
   extra mangles non-ASCII through the shell/intent path.
3. **Never send on unverified text.** Whatever the entry method, read
   the field back (dump or screenshot) and compare exactly before any
   submit tap. A sent message is not editable.

### Single-driver lock — how parallel agents share one phone

Every driver (CLI, script, cron job, interactive session) takes the
same exclusive lock for its whole run:

- A lockfile on the host (JSON: owner label, pid, acquired-at,
  heartbeat-at, random token), heartbeated every ~15s.
- If a live driver holds it, a new command **fails closed** with a
  `phone-busy` error naming the holder — it never queues silently and
  never drives over the other lane. A `--lock-wait SEC` flag polls for
  the lock instead of failing immediately. Global flags go *before*
  the subcommand.
- A lock is stale-reclaimed only when its heartbeat is >120s old, or
  its owner pid is dead with heartbeat >30s old. Never delete another
  driver's fresh lockfile.
- **Multi-step manual work runs inside ONE hold**: wrap the whole
  script (`hold -- bash steps.sh`), not each command — the lock lasts
  one child process.
- An *unlocked* raw-adb driver is exactly the hazard the lock exists to
  prevent; tooling that bypasses the wrapper CLI must still create and
  heartbeat the same lockfile.

## 7. Failure lessons worth keeping

- **IME bind flake:** after switching to ADBKeyboard, the already-focused
  field may not bind to the new keyboard and the broadcast goes nowhere.
  Re-tap the field after the switch, then broadcast. If text didn't
  land, check which IME is actually active before retrying.
- **Clear before you type.** A field that already holds text keeps it —
  new text appends. One stale draft left in a composer is a wrong send
  waiting to happen. When discarding a composer, use the app's Delete
  option on its save-draft dialog, never Save.
- **Never trust counts alone.** Badges truncate, list counts drift
  between reads, and relative-time strings mutate between dumps
  ("55m" → "56m"), which breaks signature-based dedupe. Verify by
  *content inventory* — the actual item texts keyed by stable IDs.
- **Empty reads can be a rendering artifact.** Opening an item from a
  "new items" tile can render an empty detail/inventory even when the
  content exists; the same item opened from the main list row reads
  fine. An empty read is a prompt to re-read by another route, not
  evidence the content is absent.
- **Clipboard is not a read channel.** On modern Android,
  `dumpsys clipboard` returns nothing (redaction). If you need text the
  app put on the clipboard, paste it into a field you control and read
  the field.
- **Wireless rediscovery:** wireless-debugging IP/port rotate. Find the
  current endpoint via `adb mdns services`; if that returns empty (it
  does, sometimes, with the phone right there), browse with the OS's
  Bonjour tools (`dns-sd -B _adb-tls-connect._tcp local`). If
  `adb connect` says "No route to host" while ping and a raw TCP
  connect both succeed, the *adb server* is wedged — `adb kill-server;
  adb start-server` is the fix, and only then (it drops every other
  endpoint too).
- **"Plugged in but invisible" is usually electrical.** Check both
  sides: host USB tree (did any new device enumerate?) and phone
  (`dumpsys battery`: AC-powered with USB-unpowered + `dumpsys usb`
  disconnected = the cable lands on a wall brick or charge-only path).
  No software fixes a cable that never reaches the host. A *locked*
  phone still enumerates; total silence is a cable/path problem, while
  enumeration + `unauthorized` is the §4 prompt flow.
- **A wedged app surface is not content.** An app error screen ("something
  went wrong / Retry") after heavy automation is a load failure: stop,
  let it cool down, retry on the normal cadence. Force-stop + relaunch
  clears it when a Retry tap doesn't. Don't hammer it.

## 8. Safety rules

- The human approves anything that leaves the device — sends, posts,
  purchases, submissions — on the exact content, before the tap.
- Verify identity surfaces in-app (e.g. which account a composer will
  post as) on a fresh dump before typing; a wrong-account action is
  silent and effectively irreversible.
- Never change the phone's PIN/pattern/biometrics, never revoke
  debugging authorizations or unpair hosts, and never enter credentials
  at a system identity prompt — those belong to the human, on the phone.
- Screenshots and UI dumps can contain anything on the screen. Treat
  them as private data: working files only, never shared out.
- Credentials and codes are never printed, logged, or written to files —
  refer to them by fingerprint (length, hash prefix) when you must
  reference them at all.
