# CarrierGUI architecture & gotchas

## DCS Lua state map

CarrierGUI is split into three pieces because no single DCS Lua environment can
reach everything it needs. Verified through (painful) trial and error.

| Environment | Has | Lacks |
|-------------|-----|-------|
| **Hook env** (`carrier-gui-hook.lua`) | `DCS.*`, `net.*`, `DialogLoader`, `lfs`, `dxgui`, `Skin` | mission scripting |
| **`net.dostring_in("server", ...)` sandbox** | `trigger.action.*`, `env`, `timer`, `Group`, `Unit`, `coalition`, `atmosphere`, std libs | `a_*`, `mission.trig`, MOOSE |
| **`a_do_script` env** (the bridge) | the above **+** `env.mission` readable **+** `controller:setTask/pushTask` | still no `a_*`, no `mission.trig` |
| **Trigger action-string eval env** | `a_*`, `c_*`, all DCS scripting | (this is where the patcher's lights triggers run) |

`a_set_carrier_illumination_mode` lives only in the last env, which is why the
**lights** buttons require the patcher to write native mission triggers — the
bridge can't reach that function.

## Data flow

```
button click (hook env)
   └─ net.dostring_in("server", 'trigger.action.setUserFlag("N", true)')
        └─ bridge poll loop (1 Hz) sees flag N == 1
             ├─ beacons  → controller:pushTask(WrappedAction ...)
             ├─ wind     → controller:setTask(Mission route, action="Off Road")
             └─ marshall → trigger.action.outText(...)
        └─ lights flags (10-14) are seen by patcher-written triggers instead,
           which call a_set_carrier_illumination_mode in the trigger eval env
```

The hook also reads a flag back via `net.dostring_in("server", "return ...")` to
detect whether the current mission is patched (bridge sets
`carriergui_bridge_loaded` on load; the panel shows "Bridge online" vs
"NOT PATCHED").

## Gotchas (do NOT relearn these)

### Trigger format (patcher)
- **DCS has no `triggerStart` predicate.** Use `triggerOnce` (one-shot; pair with
  a `c_time_after seconds=1` rule for "mission start") or `triggerFront`
  (rising-edge). An early build used `triggerStart` and DCS *silently* never
  fired anything.
- `triggerFront` flag actions **must clear the flag** afterward (`a_clear_flag`)
  or the next press isn't a rising edge and won't fire.
- Flag references in rules are **strings**: `["flag"] = "11"`, with `["value"] = 1`.
- An entry needs `["eventlist"] = ""` and `["colorItem"]`.
- Inline script action shape is just `{ ["text"] = ..., ["predicate"] = "a_do_script" }`
  — no `zone_list` / `meters` / `file`.
- **A trigger lives in five places with the same index N**: `trigrules[N]`
  (editor only) and `trig.conditions/actions/func/flag[N]` (what the game
  runs). Writing only one side does nothing. The first `["actions"]` in the
  file is NOT reliably `trig.actions` (pydcs puts `result.blue.actions` first).
  Parse the file; never regex for a table name. See "Patcher v2" below.
- `a_set_carrier_illumination_mode(unitId, mode)` is a trigger action, called
  directly in the `trig.actions` string (not inside `a_do_script`). Modes are
  -2 OFF, -1 AUTO, 0 NAV, 1 LAUNCH, 2 RECOVERY.
- Mission files use **LF**. The patcher does bytes I/O — `read_text` would
  CRLF-translate on Windows (and `read_text(newline=)` is Python 3.13+, but the
  bundled interpreter is 3.12).

### Hook / dxgui
- Hotkey is lowercase: `"Ctrl+Shift+c"`. Capital `C` doesn't fire.
- Register the hotkey via `window:addHotKeyCallback(...)`, **not** `DCS.bindHotKey`
  (which doesn't exist in this env).
- Build the window with `DialogLoader.spawnDialogFromFile`, not `dxgui.Window.new()`.
- Create the window in `onSimulationFrame` (lazy), not `onSimulationStart`.
- `addHotKeyCallback` only binds after `setVisible(true)` has been called once.
- **`setVisible(false)` destroys the dialog.** Hide via `setSize(0, 0)` while
  keeping `setVisible(true)`.
- Reference implementation that works: `DCS-SRS-OverlayGameGUI.lua`.

### Bridge
- Idempotency guard `_G.__CARRIER_GUI_BRIDGE_LOADED` (the load trigger can run more
  than once).
- Beacon params are cached by **unit name** (`unit:getName()`), not group name.
- Ship route tasks use `action = "Off Road"`; `"Turning Point"` is aircraft-only.
- DCS Lua is 5.1 — no `goto`/`continue`, no `_ENV`; use `setfenv`.

### Build / packaging
- The patcher needs a Python interpreter. The release bundles the official Python
  **embeddable** distribution in `Patcher/python/` so end users install nothing.
  It's gitignored; `Tools/build_release.py` fetches it at build time.

## Elevator control (experimental — v1.4 ELEVATOR tab)

ED *built* player-facing carrier elevator control and then disabled it. Evidence
in the stock install (`Mods/tech/Supercarrier/`):

- `AirBossScreensUI/Elevators.lua` — a 4-button AirBoss "Elevators control" screen
  wired to a native engine global **`setElevatorCommand(shipId, idx 0-3, cmd)`**
  (`cmd` 1 = down, 2 = up). Every `onChange` handler is **commented out**.
- The state read-back (`room.elv_state[]`) is still live, so the engine *tracks*
  elevator positions for the UI even with command disabled.
- `AirBossScreensUI/AirBoss.lua` never even instantiates the Elevators screen
  (`construct()` builds map / ship_state / ship_navigation / lights_control only).
  So it's disabled at two levels.
- It mirrors the `ship_navigation` (AirBoss speed/heading order) architecture,
  which DOES work and sync in MP — so the disable may not be a sync failure.

### What the in-game probe found (v1.4-beta, 2026-06-19)

The hook's diagnostics block probed every Lua state it can reach:

```
elevator fn probe: hook=nil  gui=nil  export=nil  server=nil
```

`setElevatorCommand` is **not** a global in the hook env, nor in the `gui`,
`export`, or `server` states (all returned `nil`, not `n/a` — the probes ran).
Two corroborating facts from the stock files:

- `setFoulDeck` / `setDesiredRope` / `adjustGate` (the functions the LSO patch
  calls) are **plain Lua functions defined in `PLATCameraUI.lua`** that just
  toggle GUI widgets — they are *not* engine globals and not proof of Lua→sim
  control.
- `setElevatorCommand` is **defined nowhere** in any shipped Lua file; it is only
  *referenced* (commented out) in `Elevators.lua` as `base.setElevatorCommand`.

So it can only be a C++ engine global injected into the **AirBoss screen Lua
state** — the private state where `Elevators.lua`/`AirBoss.lua` run, which the
GameGUI hook cannot reach via any shared state. `edSupercarrier.dll` ASCII-string
scan: `AirBoss`/`Supercarrier` present, but `setElevatorCommand` (and even
working siblings like `setFoulDeck`) absent — inconclusive (names likely live in
core DCS bins, not this DLL), so it does **not** prove the binding was cut.

### How the ELEVATOR tab drives it now (file bridge)

Because the hook can't call the function, the tab uses a file-IPC bridge — the
same pattern as the LSO foul/wire/zoom controls:

1. RAISE/LOWER write `Saved Games/DCS/carriergui_elev_cmd.txt` = `"idx,cmd"`.
2. `LSO/Enable-ElevatorTools.ps1` patches `AirBossScreensUI/AirBoss.lua`,
   injecting a probe + command poll into `update(shipId)` (runs **inside** the
   AirBoss state, with a valid `shipId`). It calls `setElevatorCommand(shipId,
   idx, cmd)` and writes `carriergui_elev_result.txt`.
3. The hook reads that result file each poll → `lblElevStatus` ("Bridge: ...").

The injected probe prints to dcs.log + the result file whether the engine fn is
`function` or `nil` **in the AirBoss state** — that is the definitive existence
test the hook probe can't give. `update()` only ticks when the AirBoss room is
active, so the in-game AirBoss/deck UI must be open. `setElevatorCommand` needs
the carrier object id; the hook gets it from `CG_QUERY` (`id=` → `carrier.shipId`)
but the *patch* uses the `shipId` C++ hands `update()` directly.

### RESOLVED (2026-06-20) — DEAD END

Ran `Enable-ElevatorTools`, loaded a CVN mission, drove the bridge. The patched
`AirBoss.update()` ticked and processed a command; `carriergui_elev_result.txt`:

```
setElevatorCommand=nil (binding absent) idx=3 cmd=1
```

`setElevatorCommand` is `nil` **inside the AirBoss screen state itself** — the
exact `_G` where `Elevators.lua` expects it. So ED removed the **engine binding**,
not just the UI. The commented-out `Elevators.lua` calls reference a function that
no longer exists in any reachable Lua state. **There is no Lua-mod path to command
the Supercarrier elevators in current DCS** — only a restored ED binding (or an
out-of-scope native DLL/memory hack) could do it. The "mods make it possible"
rumor does not hold for current builds.

Remaining long-shot (NOT pursued, ~low odds): the binding *might* be injected only
when the Elevators screen is actually instantiated (`Elevators.create()`, never
called by stock). But `Elevators.lua` accesses it as a plain state global, not a
per-screen param, so a cut binding is by far the likeliest explanation.

**Long-shot test queued (2026-12-01):** prompted by a trailer claiming working
elevators. `Enable-ElevatorTools.ps1` probe v2 now calls `require('Elevators').create()`
inside the AirBoss state, re-checks `setElevatorCommand` before / after / ~600
updates later, scans the state for any `elev` key and dumps `base.Airbase`.
Results go to `carriergui_elev_result.txt` + dcs.log (`CARRIERGUI ELEV`).
Stock files re-checked on DCS 2.9.32.30490: buttons still commented out. Not run yet.

Cleanup: revert the now-pointless core-file patch with `LSO/Disable-ElevatorTools.ps1`.
The CarrierGUI ELEVATOR tab is kept as a documented negative result (the probe
line shows the dead end); the hook/dlg stay IC-neutral.

### Other solutions considered (all dead, 2026-06-20)

- **Set the model draw argument from script.** No setter on the mission `Unit`
  object — only `getDrawArgumentValue` (read). A real setter (`setArgument(obj,
  arg, val)`) exists ONLY in the DemoScenes/encyclopedia render API
  (`Scripts/DemoScenes/*`), which operates on non-networked menu models, not
  mission units. There is a standing ED **wishlist** asking for a script function
  to animate units — i.e. it officially does not exist.
- **Indirect AI deck logic** (spawn/despawn AI to make the deck manager cycle an
  elevator): unreliable, can't pick elevator/timing, modern SC elevators barely
  move even for AI. Not a control method.
- **Static-object fake**: statics don't animate or move vertically and can't carry
  aircraft. (Community "deck template" tools only spawn/remove static dressing.)
- **3D/EDM model mod**: huge effort, fails IC, and still can't *drive* animation
  without an engine binding — only a permanently up/down static variant.
- **Olympus / LotATC / MOOSE Airboss**: all use the same sanctioned API; none
  expose elevator control.
- **Native DLL/memory hack**: the only thing that could touch the C++ elevator
  state, but a client hack can't sync (server is authoritative), a server hack is
  a ToS/anti-cheat/maintenance nightmare, and it breaks every patch. Out of scope.

Only real paths to *direct command*: ED restoring the binding (worth a wishlist
+1 — the disabled UI is in their files), or a native hack (not viable).

### ⚠ CORRECTION (2nd pass) — elevators DO move in MP, via the AI deck cycle

The "dead end" above applies only to **direct command**. A second pass found the
elevators are alive and server-driven in stock DCS:

- **The animation args are documented in the ship DB** (`CoreMods/tech/USS_Nimitz/
  Database/USS_CVN_7X.lua`, identical on 71/72/73/74/75 *and* Heatblur's Forrestal —
  an engine-wide convention):
  ```lua
  GT.animation_arguments.elevators        = {57, 58, 59, 60}
  GT.animation_arguments.elevators_doors  = {47, 48, 53, 54}
  GT.animation_arguments.elevators_fences_top    = {27, 29, 31, 33}
  GT.animation_arguments.elevators_fences_bottom = {28, 30, 32, 34}
  ```
- **`GT.Elevators` is a live, data-driven elevator system** in
  `USS_Nimitz_RunwaysAndRoutes.lua` (~line 466) — *active, not commented out*:
  ```lua
  -- ElevatorTypes : SPAWN = 0, DESPAWN = 1, BOTH = 2
  { ElevatorIdx = 1, ElevatorType = 1, TerminalIdx = 1, Points = {...} }
  ```
  Nimitz-class: **elevators 1/2/3 = DESPAWN**, **elevator 4 = SPAWN**, each with a
  taxi route down to the hangar deck (`y = 8.45`, matching `hangar_deck` in
  `GroundCrew.lua`; flight deck is `y = 20.1494`). Flight-deck parking spots are
  named for their lift (`lift1_1`, `lift2_2`, …) with despawn timers
  (`3.0*60.0` = 3 min).
- **ED's own FAQ**: *"The elevators work automatically for the AI to move aircraft
  off the deck to prevent over-crowding. Later with the inclusion of the Air Boss
  station, players will also be allowed to manually raise and lower them."* — the
  manual half was never delivered, matching the commented-out `Elevators.lua`.

**Why this matters for MP:** the AI deck cycle runs on the **server**, so the
elevator motion it produces is authoritative and replicates to every client. The
lever was never a command function — it is **AI deck traffic**. Inducing that
(spawning AI onto the boat → elevator 4 up; letting AI despawn at a lift spot →
elevator 1/2/3 down) uses only sanctioned mission scripting: **IC-safe, no core
file edits, MP-native.**

**Instrument shipped (v1.4):** `CG_QUERY` now reads args 57-60 / 47,48,53,54 via
`getDrawArgumentValue` **in the mission (server) state** — authoritative values —
into `carrier.elevArgs` / `carrier.elevDoors`, and `readShipState` logs
`ELEVATOR n MOVED a -> b` to dcs.log on any change. Pure read, no UI yet. Use it
to confirm whether/when elevators cycle, then build the induced-movement trigger.

## beta61 (2026-12-13): F10-menu buttons, Saved-Games images, NVG patch check

All three are **written and unit-tested outside DCS, not yet flown.** Check the
`CarrierGUI` lines in dcs.log on the first session.

- **F10 menu driver.** With no bridge in the mission (`bridgeStatus == 'missing'`)
  `fireFlag` hands the flag to `f10Fallback`, which reads the client-side F10
  "Other" tree (`RadioCommandDialogsPanel.getDataParameter('menuOther')`) and
  calls `command:perform()` on the one leaf whose path matches the button by
  whole words (`F10_MAP`). Zero or several matches = report on the status line,
  press nothing. Several carriers are narrowed by `carrier.callsign`.
  - Open question: is `RadioCommandDialogsPanel` reachable from the hook env?
    The one-shot `F10 probe (panel/missionCommands): hook=… gui=… mission=…`
    log line answers it. If `hook=false`, the fallback is a file-IPC patch of
    `Scripts/UI/RadioCommandDialogPanel/RadioCommandDialogsPanel.lua` (same
    pattern as the LSO tools).
  - The menu only exists while the player is in a unit (not spectator / LSO slot).
  - Every scan that changes is dumped to `Saved Games\DCS\CarrierGUI\f10menu.txt`
    — use those dumps to tune `F10_MAP` to a server's real wording.
- **Images from Saved Games.** `dbImgSG` / `mScopeImgSG` are `picture` statics;
  the hook points them at `Scripts\Hooks\deck_overhead.tga` / `radar_scope.tga`
  with `getSkin`/`setSkin` when the install-folder copy (wiped by every DCS
  update) is missing. `picture.file` can be set at runtime (stock PLATCameraUI
  and the ME briefing images do it); `bkg.file` cannot (beta22 finding).
- **NVG patch check.** `lsoPatchInstalled()` looks for the patch markers in
  `PLATCameraUI.lua` and `gui.fx`. When absent the dial reads `N/A` and the LSO
  status line says to re-run `Enable-LsoTools` instead of silently doing nothing.

## beta62 (2026-12-13): flat chrome + restyled DECKBOSS — not yet flown

Scope is deliberately the shared chrome and one tab, so a skin that renders
wrong in DCS cannot take the other tabs' buttons with it. Rollback copies of
beta61 are in `known-good-beta61-backup/`.

- **Flat buttons** (`mkFlatBtnSkin` in the dlg, `flatBtnSkin` in the hook — keep
  the colours in step) are the stock colour-only `buttonSkin_msg` with every
  state's nine `bkg` cells + text overridden, `minSize` zeroed (the base forces
  75 px wide). Used by the tab bar, OUT, and every DECKBOSS button. Other tabs
  still use stock `buttonSkin` until this is seen working.
- **Lit state = runtime `setSkin`** with the `FLAT.*` tables: active tab
  (`paintTabs`, plus the `tabUnder` amber strip moved by `setBounds`), and the
  last-commanded lights / beacon / conga choice (`paintSys`, `carrier.sys`).
  `carrier.sys` is only updated when `fireFlag` reports the command was sent,
  and is cleared on mission load. It is what the panel last asked for, not ship
  state.
- **Title strip = window caption** (`updateTitle`, 1 Hz): ship, BRC, speed, data
  source. No layout shift — every tab keeps its coordinates.
- **Section bars / cards / zebra rows** are plain solid statics (`secBar`,
  `card`). The ON DECK table is one label per cell (`dbR<i>M/A/X/Z`).
- `Mockups/beta62-deckboss-preview.png` is an offline render of the dlg table
  with the DCS font (not a screenshot).

## beta63 (2026-12-13): flat style on every tab — not yet flown

Rollback copies of beta62 are in `known-good-beta62-backup/`.

- `ButtonSkin` (the default for `btn()`) is now the flat `SegSkin`, so every
  button on every tab is flat. Variants: `SegSmSkin` (C / U row buttons),
  `PrimarySkin` (CONNECT), `WaveSkin` / `CutSkin` (LSO lights). Nothing sets the
  stock `buttonSkin` at runtime any more.
- WAVE OFF / ROGER BALL / ADD POWER latch swaps `FLAT.wave`/`FLAT.waveLit` and `FLAT.cut`/`FLAT.cutLit` (lit 5 s / 3 s / 1 s, `LIGHT_SECS`). Flags 210 / 211 / 216; the bridge sends the text only to the player jet in the groove (`findGrooveJet`), nobody else
  (it used to drop a Static text skin onto the button).
- The active recovery CASE button is lit amber (`FLAT.segAmber`, in `paintSys`).
  INTO WIND buttons are not lit: they are one-shot commands, not a state.
- Section headers sit on strips made by `bar(key, y, h)` (`<key>Bg`, `<key>Ln`);
  the hook appends those names to the per-tab widget lists in one block just
  before the LED skins. No scope or table moved, so hook plotting maths is
  unchanged. Table grids use grey rules; scopes keep a (softer) green frame.
- LSO NEXT / UPCOMING is one label per cell (`lsoR<i>M/P/A/G`, heads `lsoCol*`),
  replacing the padded single-string rows that did not line up in a
  proportional font. RESET CAM moved off the header line to beside the value.
- `Mockups/beta63-tabs-preview.png`: offline render of the dlg (not a screenshot).

## beta64 (2026-12-13): F10 bridge, single-fire clicks, NVG OFF/ON

From the first in-game log of beta63 (DCS 2.9.33, multiplayer client):

- **The F10 "Other" menu is not reachable from the hook.** Probe result:
  `RadioCommandDialogsPanel` is not in the hook's Lua state, and
  `net.dostring_in` for gui / mission / export / config returned nothing usable
  on a client. The menu lives in the "Main lua Environment" (`Scripts/autoexec.lua`).
  So the direct driver from beta61 is gone and replaced by a bridge:
  `F10Bridge/Enable-F10Bridge.ps1` appends `F10Bridge/f10bridge-inject.lua` to
  `Scripts/UI/RadioCommandDialogPanel/RadioCommandDialogsPanel.lua`. The inject
  registers a `dxgui.AddUpdateCallback` tick and talks to the hook through
  three files in Saved Games\DCS (`carriergui_f10menu.txt` heartbeat + leaf
  paths, `carriergui_f10cmd.txt`, `carriergui_f10ack.txt`). It only ever
  performs leaves whose command has an `actionIndex` (mission commands); radio
  messages are refused. Word matching (`F10_MAP`) is unchanged. The hook logs
  every leaf path (`F10: ...`) when the menu changes, for tuning.
  Tested offline end to end (bridge + hook through real files); **whether the
  update callback ticks in-sim, and the real servers' menu wording, are not yet
  confirmed in DCS.**
- **Every button fired twice per click**: `wireClick` attached both the change
  and the mouse-down callback and a Button raises both. Now one fire per click.
- **NVG**: OFF | ON buttons replace RESET CAM (which was the same as OFF).
  `carrier.nvgPatch` is `true` (Lua + shader: gain dial), `'onoff'` (Lua patch
  only, from `Enable-LsoTools.ps1 -NoShader`: OFF = raw feed, ON = stock green,
  no gain, shader untouched), `false` (nothing installed) or `nil`.
- **Olympus**: the client logs once per change whether a carrier was recognised
  and, when not, which ship types are in the feed (for extending `CV_PAT`).
- **Olympus, BRC and FB both blank (reported on beta63, cause not yet known):**
  that state means `compute()` found no carrier in the feed. The decoder now
  knows the four fields later Olympus releases added (66 cargoWeight,
  67 drawArguments, 68 customString, 69 customInteger); the old decoder still
  recovered name/position/heading on such a feed by resync, so this is
  hardening, not a confirmed fix. On every change of carrier state the client
  now logs one `feed:` line (bytes, units, categories, unknown field indices)
  and, when no carrier is recognised, the ship types present.

## beta65 (2026-12-13): F10 bridge v2, Olympus scope

Second in-game log (beta64, Hornet School server):

- **Bridge v1 never ran.** The patch was installed (file verified), but no
  bridge file was ever written and nothing reached dcs.log: `print` in the
  game's main Lua state does not go to the log, and v1 had a single tick source
  (`dxgui.AddUpdateCallback`) plus a silent early return. Cause not identified.
- **Bridge v2** (`F10Bridge/f10bridge-inject.lua`, marker `CARRIERGUI_F10_BRIDGE_v2`):
  three independent tick sources - the GUI frame callback, `timer.scheduleFunction`
  (what the radio menu itself uses in-sim; re-armed on every `initialize`, i.e.
  cockpit entry), and wrappers around the module's own calls (`initialize`,
  `addOtherCommand`, `onMsgEvent`, ...; originals run untouched, our part after,
  in pcall). It writes `carriergui_f10boot.txt` at load and on cockpit entry
  (which globals exist, which sources registered, tick counts), logs through
  `log.write` under `CarrierGUI-F10`, and puts per-source tick counts in the
  heartbeat line. The hook copies the boot report into dcs.log
  (`F10 bridge report: ...`).
  Tested offline with each source alone, and by loading the real stock script
  plus the bridge in a stubbed game and pressing an item through the real
  `addOtherCommand` / `DoMissionAction` path. **Still not confirmed in DCS.**
- **Olympus gives no BRC/FB on other servers.** The log showed an 8-byte feed
  (0 units): the Olympus host was not the machine running the mission being
  flown. Olympus only describes its own DCS server, so on a public server the
  panel has no ship data at all. The client now says so in the log and the
  status line. A local ship-data source for such servers does not exist yet.
- The Olympus watchdog blanked the status line every second, wiping button
  feedback; status messages now hold for 6 s.

## beta66 (2026-12-13): server command channel over private chat

Goal: a server-side piece an admin can drop in, so the panel's buttons work
for any player with no client game-file patch.

- **`Server/carrier-gui-server.lua` v2** (server GameGUI hook) keeps the bridge
  injector and adds a command channel. On `onPlayerConnect` /
  `onPlayerChangeSlot` it sends the player a private line
  `[CarrierGUI] server bridge v1 ready bridge=<0|1>` (`net.send_chat_to`).
  `onPlayerTrySendChat` takes lines matching `#cg <cmd> <arg>` out of the chat
  (returns `''`), and for `flag <n>` sets that mission flag if `n` is in a
  fixed whitelist (1-8, 10-14, 100-106, 200-204, 210-216), then answers
  `[CarrierGUI] ok <n>` or `err ...`. Optional `ALLOW_UCIDS` list. No player
  text is ever executed. Same mechanism as SRS auto-connect.
- **Hook**: `chatFallback` runs first in `fireFlag` (after relay). It only
  sends after the server has announced itself (and only trusts lines from
  `net.get_server_id()`), so nothing is typed into the chat of a server
  without the hook. No answer within 5 s drops the channel.
  Order is now: relay -> server chat channel -> client F10 bridge -> local flag.
- **Mission bridge runs sandboxed.** Loaded with io / lfs / os absent it still
  builds its 31 F10 commands and its poll keeps running, so the server hook
  needs no MissionScripting.lua change. File features (ship state file, LSO
  events) are simply off there.
- **Bridge bug fixed:** `FLAG_WIND[100] = nil` is no table entry, so the poll
  never saw flag 100 and "Turn Into Wind > Stop" did nothing. Now `false`.
- Handoff package: `dist/CarrierGUI-ServerHook_v1.3-beta66.zip` (hook, bridge,
  `Server/SERVER-HOOK-README.txt`).
- All of this is tested offline only (stubbed DCS on both ends).
  **Not yet run in DCS.**

## Patcher v2 and test mission (2026-12-13)

- **`Patcher/patch_miz.py` never produced a working trigger.** It wrote
  trigrules-shaped tables into the first `["actions"]` table in the file:
  `trig.actions` in an editor-saved mission, `result.blue.actions` in a pydcs
  one. The game runs `trig.func[i]`, which never referenced them. Its lighting
  mode numbers (0..4) were also wrong.
- **Rewritten.** It now parses the mission (a small string-aware Lua data
  parser, no dependencies, runs on the bundled Python 3.12) and writes each
  trigger in all five places the Mission Editor does, in the editor's own
  string forms (see `generateTriggerConditions / Actions / Func2` in
  `MissionEditor/modules/me_trigrules.lua`).
  - Lights: `triggerFront` on flags 10-14, the native action for every carrier
    unit id found in the mission, then `a_clear_flag`.
  - Bridge loader: `triggerOnce` / `c_time_after(1)` / `a_do_script`.
  - Our triggers are recognised by their comment (`CarrierGUI: ...`). Old-format
    junk is removed on patch; re-patching is idempotent; `--revert` removes our
    triggers (only trailing commas remain in a pydcs file). Revert refuses if
    someone added triggers after ours in the editor.
  - Tested offline on a pydcs mission and two editor-saved ones by compiling
    and running the trigger strings with the game's `a_*` / `c_*` stubbed, and
    the patched test mission loads on the dedicated server with no script
    errors. **Lights not yet seen working in DCS.**
- **Bridge loaded twice** on the dedicated server when the mission was patched
  too (two "Bridge online" lines): the hook's `net.dostring_in('server', ...)`
  copy and the mission trigger's copy did not see each other's
  `_G.__CARRIER_GUI_BRIDGE_LOADED`. The guard now also checks the mission-wide
  user flag `carriergui_bridge_loaded`; one bridge confirmed in the server log.
- **`Tools/gen_recovery_mission.py`** builds `CarrierGUI-RecoveryTest-v1.0.miz`
  (day CASE I; two waves, 4-level overhead stack, 3 marshal flights, tanker,
  two client slots), sequenced from the first player taking a slot. It logs
  `[CarrierGUI test] ...` lines to the server's dcs.log.

## Olympus on the same PC: HTTP 400 (2026-12-14)

- Olympus' backend is registered with http.sys under the address in its
  `olympus.json` (`localhost` by default). A request whose Host header is
  anything else (e.g. `127.0.0.1:4512`) gets
  `400 Bad Request - Invalid Hostname` before Olympus ever sees it.
- The client now sends `Host: localhost:<port>` for any loopback address, and
  explains a 400 in the status line. Typing `localhost` in the panel works on
  older builds too.
- Checked with unauthenticated requests against the local server: Host
  `127.0.0.1` -> 400, Host `localhost` -> 401 (reached Olympus, wants the
  password). An authenticated read from the panel is not yet confirmed.

## beta67 (2026-12-14)

- **LSO ceiling.** `readPatternState` drops every aircraft above
  `LSO_CEIL_FT` (1500 ft) before the plot, the roster and the auto-grader see
  it. The pattern feed itself is unchanged (still everything inside 12 nm), so
  TOWER / MARSHALL are unaffected. Seen in the test mission: the overhead
  stack (2000-5000 ft) was drawn on the LSO tab.
- Olympus client: loopback Host header fix (see the HTTP 400 section above).

## First live test on the local dedicated server (2026-12-14) - still beta67

Three faults found, all from the logs:

- **BRC read 354 with the ship on 263.** Olympus v2.0.5 sends a `Coords` as
  four doubles (32 bytes; its own front end reads and discards the fourth).
  The client assumed 24, so every field after the position was lost: heading
  and speed stayed nil (shown as 000 true = 354 magnetic in the Caucasus, 0 kt)
  and each unit hit the resync path. `decodeUnits` now tries both sizes and
  keeps the one that follows the feed; the feed log line names the size.
  Tested on synthetic feeds built from the v2.0.5 field list, not yet against
  the live feed.
- **No panel command reached the server hook.** The game offers a chat line to
  the hooks loaded LAST first and stops at the first one that returns anything
  (`API/Sim_ControlAPI.md` says "in order of loading"; a two-probe test showed
  the opposite). Another hook on the server returns every line it does not
  want, so `onPlayerTrySendChat` in ours never ran. Now:
  - the panel sends `#cg flag <n> <seq>` as a DIRECT message to the server
    (`net.send_chat_to(line, net.get_server_id())`), retrying as team chat
    after 2 s;
  - the server hook takes the line in `onPlayerTrySendChat` (and drops it) or,
    when the chain never reached it, in `onChatMessage`; `<seq>` makes a
    second copy a no-op.
  Verified on the server with a temporary hook sending as the server (player
  id 1): commands arrived via `onChatMessage`, flags were set, the bridge
  turned the carrier into wind. A real client sending the direct message is
  not yet confirmed.
- **Test mission never started.** The player sat in an LSO station, which
  `coalition.getPlayers` does not list. The mission now also checks the slot
  list, and the server hook publishes `carriergui_seated` (players in any
  slot) as a mission user flag.

Also: the bridge returns at once when the game loads it as a hook (it sits in
`Scripts\Hooks` for the server hook; that used to log "Failed to run"); the
test carrier has TACAN 71X, ICLS 11, Link 4 and ACLS so the beacon buttons have
something to re-issue (the bridge only re-issues beacons the mission defines).

## Second live test (2026-12-14) and beta68

Confirmed in DCS by the user / the logs: panel commands reach the server
(`command from player 2 (delivered message)`, answered in ~25 ms), the Olympus
decoder reads the live v2.0.5 feed (23 of 23 units with a position), recoveries
start from an LSO-station slot.

Fixed after it:

- **Olympus headings are MAP-GRID headings.** Ship on a grid-west course:
  Olympus 270.0, Tacview true 274.8 (convergence 4.8 deg at 40 E, Caucasus).
  Offsets from lat/lon are in the true frame, so every deck / pattern position
  was turned about the ship by the convergence (patio jet: real +24 m to
  starboard, computed +12 m). `compute()` now converts lat/lon with the game's
  `terrain.convertLatLonToMeters` when `require('terrain')` works in the hook
  state (sanity-checked; falls back to lat/lon and says so in the log).
  Squadron notebook note `magnetic-heading-grid-convergence` describes the same
  frame. Not yet seen in DCS: whether the terrain module answers in the client
  GameGUI state.
- **DECKBOSS mapping measured, not guessed.** From the server's Tacview
  recording: patio jet at along -140 / across +24, a jet stopped on the landing
  centreline at -11 / -15 (ship origin = mid-length). `deckXY()` in the hook:
  1.496 px/m along from the bow at picture x=5, hull centreline at y=61,
  1.6 px/m across. Area names (`deckZone`) now follow the picture.
  `Tools`-less check: scratch script plots Tacview positions on the picture.
- **BRC one degree above the PLAT cam.** The game's readout is
  `string.format('SH %03d DEG', heading)`, which cuts the decimals off; the
  panel rounded. Variation at the ship from the game's IGRF file is +6.10, so
  grid 270.0 is 263.9: PLAT 263, panel 264. `mag()` now truncates too.
- **Artwork (beta68).** `Tools/gen_scope_art.py` draws five pictures at twice
  the widget size into `Hooks/art_*.tga` (32-bit, bottom-up, same header as the
  stock PLATCameraUI pictures): MARSHALL scope, LSO CASE I/II pattern, LSO
  CASE III final, TOWER CASE I holding circle, TOWER CASE II/III marshal
  radial. Geometry is the dialog's own, so live blips land where they did.
  - Dialog: five `picture` statics (`artMar`, `artLso1`, `artLso3`, `artTwr1`,
    `artTwr3`) on layer 3. The ~500 widgets of the old dot-built drawings are
    moved to layer 2 by a block at the end of the dialog; live blips and labels
    stay on layer 4. A picture therefore covers the old drawing, and if it does
    not load the old drawing is still there.
  - Hook: `carrier.artList` (kept on `carrier`, the chunk is near Lua's 200
    locals), set at start-up with `savedGamesPicture()` from
    `<Saved Games>\Scripts\Hooks`, shown per tab and recovery case at the end
    of `showTab`. Log line: `artwork: N of 5 pictures set`.
  - No copy in the game folder is needed, so a DCS update cannot remove them.
  - Packaging: the three `.ozp` builders, `build_release.py`, `Install.bat`
    (now copies `*.tga` and the Olympus client) and `Uninstall.bat` know the
    new files.
  - Offline: `test_art` (right picture per tab/case; none when files are
    missing), layer check of every replaced and live widget, mock-up
    `Mockups/beta68-art-preview.png`. Not yet seen in DCS: that a `picture`
    pointed at a Saved Games file at runtime renders (the stock LSO station
    does the same with files in the game folder).
  - Found on the way, not changed: the hook lists `tvec*` / `lvec*` bearing
    leader widgets that the dialog does not define.


## beta69 (2026-12-14)

All of this is tested offline only (Lua harnesses replaying the 2026-12-14 Tacview recording of the
recovery test mission); none of it has been seen in the game yet.

**DECKBOSS**
- Beacons: one RESTART button each (TACAN, ICLS, LINK 4, ACLS). Press sends the OFF flag, the ON flag
  follows 2 s later (`carrier.restartBeacon` / `carrier.restartTick`). The lamp is lit while it is down.
- Deck lights: server hook protocol 3 checks 2.5 s after a lights flag whether the mission's trigger
  cleared it, and answers `lights <n> applied` or `ignored` (and clears the flag). The panel says "set by
  the mission" or "NOT set". Needs the new `Server/carrier-gui-server.lua` on the server.
- Aircraft numbers: each number tries eight places round its own blip and takes the first that covers no
  other blip or number. The old rule slid a number down up to 72 px, away from its jet.
- Conga line: `art_deck_conga.tga` is the deck picture with the route drawn in (`Tools/gen_scope_art.py`,
  same anchor points as `CONGA_ANCHORS`). It replaces the plain picture while CONGA is on; without the
  file the old dots are drawn.

**TOWER (CASE I)**
- The holding circle is 5 nm across, tangent to the BRC, point 1 overhead the ship: radius 2.5 nm, centre
  2.5 nm to port. `PR` was 5, so jets in the real pattern drew a circle half the size of the ring. The
  plot is now in the ship's heading frame (the feed's jx/jy are final-bearing frame, turned 9 deg).
  Recording replay: holding jets within 10 px of the ring 257 of 796 before, 792 of 796 after.
- Only jets within 10 nm are in the CASE I stack. One outside the picture is pinned to the edge and its
  label carries the range.
- Pattern names (INITIAL, BREAK, DOWNWIND, ...) are given only below 1,600 ft; above that a jet inside
  4 nm is `STACK` (shown as its nearest holding point). TRAP needs under 300 ft. Same rule in the Olympus
  client, the mission query and the mission bridge. Replay: 747 wrong names before, 0 after.
  `Export/carriergui-export.lua` and `agent/carriergui_olympus.py` still have the old rule.

**MARSHALL**
- The contact list still starts at 8 nm (those jets get marshal slots). Jets inside 8 nm are now drawn
  from the pattern feed as small dots with one "N inside 8 nm" label.

**LSO auto-paddles**
- Rules and limits from the squadron notebook note `knowledge/carrier/lso-bot-grading.md` (Marvin's LSO
  bot): positions X 1389-926 m, IM 926-463, IC 463-150, AR 150 m to the ramp, IW; slight / plain / very;
  rule sets squadron "default v3" and Hornet School "hs v1". Click the LSO grades header to switch; the
  choice is kept in `Saved Games\DCS\CarrierGUI\lso-rules.txt`. Grades `_OK_ OK (OK) -- B WO C`.
- Calibration from five AI Hornet traps: reference point touches down at deck -54 / -8 m, 22.0 m above
  the sea on deck. The old aim point (-85 / -10, 65 ft) was 31 m aft, so every pass read high.
- Not measurable from the feed: angle of attack, nose-first landing.
- Assumptions, not from the note: squadron points (_OK_ 5, OK 4, (OK) 3, B 2.5, -- 2, WO 1, C 0); the
  mean over a position is what is sized; ramp 70 m aft of the aim point; hook height over the ramp taken
  as the jet's height above its on-deck height; groove start = first step flown lined up (track within
  15 deg, lineup within 3 deg) or the centreline crossing, inside 3/4 nm; CASE III is not timed.
- The feed is about one sample a second (55 m). Groove time is good to about a second. The wire is
  carried on from the last two samples in the air; AI jets flatten in the last half second, so on the
  recorded AI traps it reads one or two wires short.
- Trap sheet has a `rules` column; a sheet in the old format is renamed `trapsheet-before-beta69.csv`.
- Pattern feed from the Olympus client now has metres to one decimal.

## beta70 (2026-12-14)

### Who sees what
- **MARSHALL** owns everything that is holding: the CCZ tracker (60 nm) on top and, under it, the
  **stack radar** that used to be TOWER's top-left picture (CASE I: the 5 nm holding circle; CASE II / III:
  the marshal radial).  Same widgets (`tc*`, `t3*`, `artTwr1`, `artTwr3`), 508 px lower
  (`carrier.STK_DY` in the hook, literal positions in the dialog).  The two angels ladders (`sBox*` /
  `stkSlot*` on MARSHALL, `tcSv*` on TOWER) are retired (kept in the dialog, always hidden): the
  datablocks and the marshal table carry the altitude.  The marshal table is 42 px narrower to make room.
- **TOWER** owns everyone who has left the stack.  New **pattern scope** (`tp*`, pictures
  `art_tower_pattern1.tga` for CASE I / II and `art_tower_pattern3.tga` for CASE III): 512 x 358, bow to
  the right, port up, 46 px per nm, ship at (312,320) -> 6.5 nm astern to 4.6 nm ahead, 6 nm to port to
  1.8 nm to starboard.  `carrier.readTowerScope()` plots the pattern feed (every airborne jet inside 12 nm):
  - bright = inbound: given a Charlie, commencing, or under 1,600 ft (2,000 ft in CASE III); datablock
    `modex altitude [INITIAL|BREAK|DOWNWIND|ABEAM|180|GROOVE|COMMENCE|BOLTER|WAVE-OFF]`;
    BOLTER / WAVE-OFF comes from the auto-paddles grade and stays 90 s;
  - dim = still holding (only where it is inside the picture);
  - an inbound jet outside the picture is pinned to the edge with its range.
  The tables and the level-off strip moved down 100 px to make room for the taller scope.
- A jet under 1,600 ft is no longer a row in TOWER's STACK (holding) table or a blip on the stack radar,
  whatever state the feed gives it (the Olympus feed cannot tell holding from commencing).  A jet that was
  given a Charlie stays in the CHARLIE'D table.

### Auto-paddles: the wire
- The beta69 wire was one wire low by construction: the aim point had been taken from where AI Hornets'
  WHEELS touch, and the game scores those traps as 2-wires, not 3-wires.  The game writes its own LSO
  result for every pass to the server log (`landing quality mark ... comment=LSO: GRADE:_OK_ : _FX_  WIRE# 2`);
  eight recorded AI traps, all `WIRE# 2`, were used to recalibrate.
- Geometry now follows the game's landing strip (`USS_Nimitz_RunwaysAndRoutes.lua`: through deck
  -45 / -10.49, 9.1359 deg left of the bow) and the HOOK, not the wheels: hook taken to touch when the jet
  is 1.2 m above its on-deck height, wire spacing 12.2 m, aim point (3-wire) 37.8 m aft of the strip's
  reference point along the strip.  Replayed at 1 Hz in four phases, the eight traps come out as a 2-wire
  on 25 of 32 replays (the rest one wire off): position once a second cannot do better.
- So the estimate is shown as `~2-wire` and does NOT drive the 1-wire / 3-wire rules.
- **Server hook v5 (protocol 4)** passes on the game's own result: a listener in the mission collects
  `S_EVENT_LANDING_QUALITY_MARK` (unit name + comment), the hook empties it once a second and sends
  `lso <ids> <wire or 0> <comment>` to the panels that subscribed (`#cg sub`); `<ids>` is every name the
  jet goes by (trailing side number, tail number, callsign, unit name; comma-joined), because the panel's
  feeds do not all name a jet the same way.  The panel then uses the
  game's wire for the wire rules, shows the game's comment beside its own grade and writes it to the new
  `game_lso` column of the trap sheet (a bare wire number is the game's, `~N` is the estimate).  A grade is
  held up to 6 s for the game's result on a server that sends them.  Server side confirmed on the local
  dedicated server (2026-12-15): "game LSO results: listening" at mission start, and every AI trap logged
  as `game LSO result: <unit name>: LSO: GRADE:... WIRE# n`.  The panel side (the `lso` chat line arriving
  and the grade row changing) has not been seen in game yet.
- Known limits: the glideslope reference is unchanged in angle (3.5 deg) and the game graded the AI `_OK_`
  where the panel still says `(H)X ... (LO)AR` on most of them; AI flies about 4.0 deg.  Not checked
  against a human pass.

### Tests (scratch, not in the repo)
Tacview replay of the test mission through the Olympus client and the hook: every bright blip within
1.6 px of the jet's true position, no holding jet drawn as inbound, no low jet missing, no datablocks over
each other (182 snapshots); stack radar unchanged apart from its position (1412 of 1423 holding sightings
within 10 px of the ring).

## Recovery test mission v1.1 (2026-12-15)

`Tools/gen_recovery_mission.py` + `Tools/recovery_test.lua` build `CarrierGUI-RecoveryTest-v1.1.miz`.

### Why v1.0 was replaced
v1.0 put its traffic at fixed map positions, but the ship steams on while the server waits for a player.
After 5.5 hours the ship had run off the end of its 81 nm route and the "5 nm astern" wave appeared about
80 nm behind it.  v1.1 puts nothing in the air until a player takes a slot, then places everything relative
to where the ship is at that moment (the script clones the late `TPL ...` groups with `coalition.addGroup`).
The ship's route is now 400 km (14 h).

### What a player gets
- at once: a section at the initial; 3 flights on the overhead holding circle (3,000 / 4,000 / 5,000 ft);
  2 flights in marshal (angels 6 / 7 at 21 / 22 nm on the final bearing); 3 flights inbound at
  20 / 36 / 52 nm; a CAP section at 45 nm; the tanker overhead
- after that: a new flight at 58 nm every four minutes while fewer than eleven flights are recovering
  (it goes to marshal instead of the ship when the stack is four deep, and every third one anyway);
  the longest-held marshal flight is let in when the stack has room
- +12 min: two jets start hot on the deck (late group `Launch`)
- a flight is removed five minutes after it lands; nobody in a slot for ten minutes stops the traffic,
  and the next player gets a fresh picture
- F10 > Other > CarrierGUI test: fresh picture, clear marshal in, launch

### What the game does by itself (measured on the dedicated server, 2.9.33.31054)
- A flight sent to land while the pattern is busy holds on a left-hand circle 5 nm across, tangent over
  the ship, centre 2.5 nm to port, at 3,000 ft and up, one flight per 1,000 ft.  When the bottom flight
  commences the others step down.  This is the stack the mission uses: it only feeds it.
- Commence: off the circle, down to 800 ft about 2 nm astern and 2 nm to port, round to the initial
  3 nm astern, up the starboard side, break, downwind 0.7 nm abeam at 600 ft.
- One flight in the pattern at a time: about one flight every four minutes (a single about 4 min from
  commence to trap, a section about 5).
- An `Orbit` (Circle) task at 250 kt is only about 2.4 nm across, so script-held orbits do not look like
  the holding circle.  Marshal flights use a race-track, which is what they should fly anyway.
- A flight routed to a waypoint descends to that waypoint's height at once; the far flights are given a
  gate 12 nm out at 10,000 ft so they show a believable height at 50 nm.

### Checks
- Offline: the script run against a model of the game (ship steaming, one landing every 4-5 min) for an
  hour, two ship headings, server up two hours before the player sits down: placements relative to the
  ship, unique names ending in the side number, stack never more than 5 deep, never nobody beyond 25 nm,
  marshal let in, landed flights removed, fresh picture for a second player.
- On the dedicated server with `--autostart 20 --debug` (nobody connected), 17 minutes: no script errors;
  first traps at 2:47 and 3:38; six traps with game wires 1, 2, 2, 3, 4, 4; stack, step-down, commence,
  marshal race-track and far flights as above.
- Not seen: the mission with a player in it (the start-on-seat path ran in v1.0 but not in v1.1), the
  F10 menu, and the deck launch - on the check the two jets sat hot on the deck for five minutes while
  recoveries went on, and an earlier version of the script then removed them, so whether they ever
  launch is not known.  Spawning on the deck with `coalition.addGroup` created nothing at all, which is
  why the launch is a late group.

## beta71 (2026-12-15): the groove clock

Reported from the first live run on the v1.1 test mission: the groove time in each grade looked right, the
running clock on the LSO tab did not.  They were two clocks.  The grade's time runs from "established on
final inside 3/4 nm" to touchdown (the grader's `p.t0` to the carried-on touchdown time); the read-out ran
from the feed's coarse `GROOVE` label to whenever that label went away.

Now there is one: `carrier.grooveShow` (auto-paddles block) reads the pass the grader is timing.  Nothing
shows until the groove starts, it counts up, stops when the hook reaches the deck or the jet was last seen
flying (`ON DECK: <modex>`), and after the pass shows the number the grade got with its band (NESA / on
time / LIG by the rule set in use).  A wave-off and a CASE III pass are not timed (`-- s`).

Tested offline (in `test_lso.lua`): silent before the groove, 0 -> 17 s, frozen on deck at 17 s, graded
17 s; wave-off, LIG and CASE III read-outs.  Not seen in the game yet.


## beta72 (2026-12-15): the marshal stack at night

Reported from the first night run: the jets did not sit on the race-track picture, the marshal table's rows
kept changing places, and nothing landed.

**What the game does at night (measured on a dedicated server, DCS 2.9.33, nobody connected).**  Every AI
aircraft with a landing task is marshalled by the game, whatever a script did with it first:

- each AIRCRAFT (not flight) gets its own level, 1,000 ft apart from 6,000 ft, in check-in order;
- its fix is angels + 15 nm on the reciprocal of the final bearing; the hold is left-hand and lies ASTRIDE
  the radial: outbound leg about 1.3 nm on the clockwise side, inbound leg about 1.5 nm on the other, the
  turn at the ship end reaching about 1.45 nm inside the fix, the far turn wherever the push time needs
  (the first lap went out to about angels + 27 nm);
- first push about seven minutes after check-in, from the bottom, then one a minute;
- approach: 6,000 ft at 21 nm, 5,000 ft at 19.8 nm, about 600 ft per nm down to 1,200 ft at 13.5 nm, then
  level, tracking from the inbound leg straight to the ship;
- first trap 13.5 minutes after mission start, then a pass every 65 - 85 s; in eight minutes: five traps and
  two foul-deck wave-offs (the jet ahead had not cleared).

**The picture.**  The old CASE III holding picture had the hold on one side of the radial and the jets were
drawn mirrored (the sign of the cross-track offset).  `gen_scope_art.py` now draws what was measured
(`HOLD_OUT`, `HOLD_IN`, `HOLD_R`, `APPROACH`), and both scopes use one convention:
`cross = nm * sin(bearing - radial)`, positive = clockwise of the radial = an inbound pilot's left.  The
ccz feed carries the bearing to 0.1 degree and the range to 0.01 nm (whole degrees were 2 px at 30 nm).

**STACK tab** (CASE II / III only, between MARSHALL and TOWER; `carrier.STACK_W`, `carrier.readStackTab`,
picture `art_stack_case3.tga`): the stack from above and from the side on one range scale (ship at the
right, 45 nm, 10.6 px per nm; side view 14.8 px per 1,000 ft), jets from the ccz feed and, inside 8 nm, the
pattern feed.  Below it: ON APPROACH (nearest first) and HOLDING (bottom of the stack first, with leg and
fix).  `carrier.tabOrder()` gives five tabs of 99 px in the instrument cases, four of 124 px in CASE I.

**A steady marshal table.**  Rows used to be sorted by range, and the level and the lead of each flight
were re-derived from range on every poll, so in a hold everything swapped all the time.  Now
(`carrier.mSlot`): a flight keeps its level once it has one; the lowest side number leads a flight; a new
flight takes the level it is already established at (level on a whole thousand, within 4 nm of the radial,
at or beyond that level's fix), else the lowest free one; a flight that has pushed (below the bottom of the
stack, coming down the radial) gives its level back and is listed first as `PUSH`, with no altitude
warning; the radio read-out is for the flight that checked in last, not the nearest.

**Test mission v1.2** (`Tools/recovery_test.lua` v3).  Day unchanged.  At night the script no longer holds
or releases anybody: four flights start 21 - 24 nm astern at 6,000 - 9,000 ft, three inbound, a new one
every 150 s, all told to land; traffic starts with the mission and does not stop when the server is empty;
landed flights are removed after 3 minutes; the deck launch is on the F10 menu only.

Tested offline: `test_stack72.lua` (a model of the measured hold flown for 20 minutes: jets drawn within
0.8 px of where they fly on both scopes; table rows and levels changed 0 times, against 62 for beta71 on the
same traffic; push, free level, sections), the earlier panel tests, and the mission script model for day and
night.  Seen on the server: the night traffic and landings above (run with the +12 min deck launch still
in).  Not seen in the game yet: the STACK tab and the new picture with live jets, and a player in the night
mission.
