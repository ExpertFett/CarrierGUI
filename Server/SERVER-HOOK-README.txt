================================================================
 CarrierGUI - server hook            (for DCS server admins)
================================================================

WHAT IT IS
  Two Lua files for a DCS server (dedicated or hosted).  With them installed,
  players who run the CarrierGUI panel can work the carrier from the panel:
  TACAN / ICLS / LINK4 / ACLS on and off, turn into wind (30 min .. 8 h, stop),
  recovery CASE I / II / III.  Every player also gets the same controls as an
  F10 > Other > "Carrier Control" menu, panel or not.
  The hook also passes the game's own LSO result for every carrier landing
  (grade, remarks, wire) to the panels, so their trap sheet shows the real
  wire instead of an estimate.

  It is a SERVER file, not a mission file: nothing goes into the .miz.

INSTALL
  1. Copy these two files into the server's
        Saved Games\<server profile>\Scripts\Hooks\
        carrier-gui-server.lua
        carrier-gui-bridge.lua
  2. Restart the server.
  Nothing else: no mission edit, no MissionScripting.lua change (io / lfs / os
  can stay sanitized), no change to the game install.

CHECK
  The server's dcs.log shows, at start:
        CarrierGUI-Server: CarrierGUI server hook loaded ...
  and at every mission start:
        CarrierGUI-Server: bridge injected (... bytes); loaded flag = true

HOW THE PANEL TALKS TO IT
  When a player joins or takes a slot, the hook sends that player one private
  chat line:   [CarrierGUI] server bridge v4 ready bridge=1
  The panel then sends its button presses as chat lines starting "#cg ".
  The hook removes those lines from the chat (no one sees them), sets one
  mission flag from a fixed list, and answers that player privately.
  It runs no code sent by players: the only thing a "#cg" line can do is set
  one of the bridge's own command flags.  All other chat is left untouched.

WHO CAN USE IT
  Everyone, by default - the same access the F10 menu gives.  To restrict the
  panel channel, list player UCIDs near the top of carrier-gui-server.lua:
        local ALLOW_UCIDS = { ['<ucid>'] = true, ['<ucid>'] = true }
  (The F10 menu stays open to everyone; remove the bridge's menu if you do not
  want that.)

LIMITS
  - Deck lights need the mission patched (Patcher\Patch Mission.bat); the
    hook alone cannot switch them.
  - The panel's ship data (BRC, final bearing, traffic) does not come from
    this hook.  It comes from DCS Olympus on the same server.
  - The bridge acts on every carrier in the mission.

REMOVE
  Delete the two files and restart the server.
================================================================
