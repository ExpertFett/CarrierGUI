#!/usr/bin/env python3
"""
gen_recovery_mission.py - build the CarrierGUI recovery test mission (v1.2).

A day CASE I recovery that keeps every scope of the panel busy, and looks the
same however long the server has been up: nothing is in the air until a
player takes a slot, and then the traffic is placed relative to where the
ship is at that moment (Tools/recovery_test.lua, built into the mission).

  on deck    2 client Hornet slots (hot) + 2 parked AI
  at once    a section at the initial (first trap under three minutes in),
             3 flights on the overhead holding circle at 3,000 - 5,000 ft,
             2 flights in marshal at 21 / 22 nm, 3 flights inbound at
             20 / 36 / 52 nm, a CAP section at 45 nm, the tanker overhead
  then       a new flight born at 58 nm every four minutes while fewer than
             eleven flights are recovering, for as long as a player is there
  +12 min    two jets launch from the deck and come straight back

The overhead stack is the game's own (5 nm circle, 3,000 ft and up, stepping
down as the bottom flight commences): the script only feeds it.

Nobody in a slot for ten minutes: traffic stops, and the next player to sit
down gets a fresh picture.  F10 > Other > "CarrierGUI test" can lay out a
fresh picture, clear every holding flight, or launch from the deck.

With --case3 the mission starts at 18:30 on a December evening instead (dark
for the next twelve hours).  At night the game runs its own CASE III marshal
for every AI aircraft that has a landing task, whatever a script does with
it first, so the night mission only feeds it (measured on DCS 2.9.33):

  at once    four flights 21 - 24 nm astern on the final bearing at
             6,000 - 9,000 ft, three more inbound at 30 / 42 / 54 nm, the
             CAP and the tanker; all told to land
  then       a new flight at 58 nm every 2.5 minutes while fewer than
             eleven flights are recovering
  the game   gives each AIRCRAFT a level 1,000 ft apart from 6,000 ft in
             check-in order, holds it left-hand at angels + 15 nm, pushes
             the bottom one about seven minutes after check-in and then one
             a minute; first trap about 13.5 minutes after mission start

The night traffic starts with the mission (nobody needs to be in a slot) and
does not stop when the server is empty.  The deck launch is on the F10 menu
only at night, so the landing area stays clear.

Usage:  python Tools/gen_recovery_mission.py [outfile.miz] [--case3] [--autostart SEC] [--debug]
        --case3      the night CASE III mission
        --autostart  lay the picture out SEC seconds after mission start with
                     nobody in a slot (for checking the mission on a server)
        --debug      log every aircraft's position every 20 s
"""
import os
import sys
from dcs.mission import Mission, StartType
from dcs.terrain import Caucasus
from dcs.mapping import Point
import dcs.ships as ships
import dcs.planes as planes
import dcs.task as task
from dcs.triggers import TriggerOnce, Event
from dcs.point import PointAction
from dcs.condition import TimeAfter
from dcs.action import DoScript
from dcs.translation import String

ARGS = [a for a in sys.argv[1:] if not a.startswith("--")]
AUTOSTART = None
if "--autostart" in sys.argv:
    AUTOSTART = int(sys.argv[sys.argv.index("--autostart") + 1])
    ARGS = [a for a in ARGS if a != str(AUTOSTART)]
DEBUG = "--debug" in sys.argv
CASE3 = "--case3" in sys.argv
OUT = ARGS[0] if ARGS else ("CarrierGUI-RecoveryTest-v1.2-CASE3.miz" if CASE3 else "CarrierGUI-RecoveryTest-v1.2.miz")
NM = 1852.0
FT = 0.3048

m = Mission(terrain=Caucasus())
T = m.terrain
# 10:00 in June is a day CASE I recovery.  The night mission starts at 18:30 in
# mid-December: dark already, and dark for the next twelve hours, because the
# mission clock runs while the server waits for a player.
if CASE3:
    m.start_time = m.start_time.replace(month=12, day=15, hour=18, minute=30, second=0)
else:
    m.start_time = m.start_time.replace(hour=10, minute=0, second=0)
# Light wind only: whichever way the mission file's wind direction is read,
# the ship's own 15 kt keeps the wind over the deck from ahead.
m.weather.wind_at_ground.speed = 3
m.weather.wind_at_ground.direction = 90
m.weather.wind_at_2000.speed = 4
m.weather.wind_at_2000.direction = 90
m.weather.wind_at_8000.speed = 6
m.weather.wind_at_8000.direction = 90

usa = m.country("USA")

# ---------------------------------------------------------------- carrier ---
# Open water south-west of Batumi, steaming WEST (BRC 270).
# pydcs Point(x, y): x = NORTH, y = EAST.
CV_X, CV_Y = -280000.0, 480000.0
cv_pos = Point(CV_X, CV_Y, T)
cv = m.ship_group(usa, "CVN-71 Roosevelt", ships.CVN_71, cv_pos, heading=270)
# 28 km/h = 15 kt.  400 km of open water = 14 hours: the server may sit for a
# long time before anyone takes a slot.
cv.add_waypoint(Point(CV_X, CV_Y - 400000.0, T), speed=28)
cv.units[0].name = "Mother"
# Beacons on the carrier, so the panel's TACAN / ICLS / LINK4 / ACLS buttons have
# something to switch (the bridge re-issues the settings it finds here).
_cvid = cv.units[0].id
cv.points[0].tasks.append(task.ActivateBeaconCommand(71, "X", "RHR", unit_id=_cvid, aa=False))
cv.points[0].tasks.append(task.ActivateICLSCommand(11, unit_id=_cvid))
cv.points[0].tasks.append(task.ActivateLink4Command(336000000, unit_id=_cvid))
cv.points[0].tasks.append(task.ActivateACLSCommand(unit_id=_cvid))

esc = m.ship_group(usa, "Escort", ships.USS_Arleigh_Burke_IIa,
                   Point(CV_X + 5000.0, CV_Y + 3000.0, T), heading=270)
esc.add_waypoint(Point(CV_X + 5000.0, CV_Y - 397000.0, T), speed=28)


def rel(astern_nm, stbd_nm=0.0):
    """A point relative to the carrier's start position.  The ship heads west,
    so astern = east (+y) and starboard = north (+x)."""
    return Point(CV_X + stbd_nm * NM, CV_Y + astern_nm * NM, T)


def land_on_carrier(fg):
    """Landing waypoint bound to the ship (pydcs land_at() only takes airports)."""
    wp = fg.add_waypoint(cv.position, altitude=0, speed=0)
    wp.type = "Land"
    wp.action = PointAction.Landing
    wp.helipad_id = cv.units[0].id
    wp.link_unit = cv.units[0].id
    return wp


modex = [300]


def name_units(fg):
    """Unit names end in a three-digit modex: that is what the panel shows."""
    for u in fg.units:
        modex[0] += 1
        u.name = "%s %d" % (fg.name, modex[0])
        u.onboard_num = "%03d" % modex[0]


def hornets(name, pos, alt_ft, kts, n=2):
    fg = m.flight_group(usa, name, planes.FA_18C_hornet, None, pos,
                        altitude=alt_ft * FT, speed=kts * 1.852,
                        maintask=task.CAP, group_size=n)
    name_units(fg)
    return fg


# ------------------------------------------------------------------- deck ---
for i in (1, 2):
    c = m.flight_group_from_unit(usa, "Client %d" % i, planes.FA_18C_hornet, cv,
                                 maintask=task.CAP, start_type=StartType.Warm, group_size=1)
    c.units[0].set_client()
    name_units(c)

for tag in ("Deck Alpha", "Deck Bravo"):
    d = m.flight_group_from_unit(usa, tag, planes.FA_18C_hornet, cv,
                                 maintask=task.CAP, start_type=StartType.Cold, group_size=1)
    d.uncontrolled = True           # parked for the whole mission
    name_units(d)

# -------------------------------------------------------------- templates ---
# Late-activated and never activated: the mission script clones them and puts
# the copies where they belong relative to the ship (Tools/recovery_test.lua).
# Positions and heights here do not matter.
def template(name, n_points, orbit_at=None, pattern=None, stop=True, land=True,
             plane=planes.FA_18C_hornet, maintask=task.CAP, unlimited_fuel=False):
    fg = m.flight_group(usa, "TPL " + name, plane, None, rel(80.0, 40.0),
                        altitude=3000, speed=500, maintask=maintask, group_size=2)
    for i in range(1, n_points):
        fg.add_waypoint(rel(80.0 - 5.0 * i, 40.0), altitude=3000, speed=500)
    if unlimited_fuel:
        fg.points[0].tasks.append(task.SetUnlimitedFuelCommand(True))
    if orbit_at is not None:
        orbit = task.OrbitAction(3000, 450, pattern)
        if stop:
            orbit = task.ControlledTask(orbit)
            orbit.stop_if_user_flag("900", True)
        fg.points[orbit_at].tasks.append(orbit)
    if land:
        land_on_carrier(fg)
    fg.late_activation = True
    return fg


CIRCLE = task.OrbitAction.OrbitPattern.Circle
TRACK = task.OrbitAction.OrbitPattern.RaceTrack
template("Direct", 1)                                    # spawn -> land
template("Via", 2)                                       # spawn -> 12 nm gate -> land
template("Marshal", 4, orbit_at=1, pattern=TRACK)        # spawn -> hold (race-track to the next point) -> 10 nm -> land
template("Station", 2, orbit_at=0, pattern=TRACK, stop=False, land=False, unlimited_fuel=True)
template("Tanker", 2, orbit_at=0, pattern=TRACK, stop=False, land=False, unlimited_fuel=True,
         plane=planes.S_3B_Tanker, maintask=task.Refueling)

# Deck launch: a late group that starts hot on the flight deck, takes off and
# comes straight back.  Tied to the ship, so it needs no map position.
lt = m.flight_group_from_unit(usa, "Launch", planes.FA_18C_hornet, cv,
                              maintask=task.CAP, start_type=StartType.Warm, group_size=2)
land_on_carrier(lt)
lt.late_activation = True
for i, u in enumerate(lt.units):
    u.name = "Launch %d" % (601 + i)
    u.onboard_num = "%d" % (601 + i)

# ----------------------------------------------------------------- script ---
cfg = []
if AUTOSTART is not None:
    cfg.append("autostart = %d" % AUTOSTART)
if DEBUG:
    cfg.append("debug = true")
if CASE3:
    cfg.append("case3 = true")
here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "recovery_test.lua"), encoding="utf-8") as f:
    lua = f.read()
marker = "local CFG = {}   --CFG--"
assert lua.count(marker) == 1, "CFG marker missing from recovery_test.lua"
lua = lua.replace(marker, "local CFG = { %s }   --" % ", ".join(cfg))

trig = TriggerOnce(Event.NoEvent, "CarrierGUI recovery test")
trig.add_condition(TimeAfter(2))
trig.add_action(DoScript(String(lua)))
m.triggerrules.triggers.append(trig)

m.save(OUT)
print("wrote", OUT)
print("  carrier : CVN-71, BRC 270, 15 kt for 14 h; %s, light wind" % ("December 18:30, CASE III" if CASE3 else "June 10:00, CASE I"))
print("  slots   : 2 client F/A-18C hot on deck; 2 parked AI")
if CASE3:
    print("  traffic : starts with the mission; the game marshals it (angels 6 up, fix = angels + 15); a new flight every 2.5 min")
    print("            first trap about 13.5 min after mission start, then roughly one approach a minute")
else:
    print("  traffic : placed relative to the ship when a player sits down; a new flight every 4 min after that")
print("  options : case3=%s autostart=%s debug=%s" % (CASE3, AUTOSTART, DEBUG))
