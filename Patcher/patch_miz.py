#!/usr/bin/env python3
"""
CarrierGUI .miz patcher  (rebuild v0.1 — reconstructed from architecture)
==========================================================================

Embeds Mission/carrier-gui-bridge.lua into a .miz mission so the in-game GUI
hook can drive it. Also injects 5 inline-action triggers (one per lights mode)
because a_set_carrier_illumination_mode() is only reachable from the trigger-
action-string eval env — not from the bridge env.

Usage:
    python patch_miz.py <path/to/mission.miz>      # patch
    python patch_miz.py --revert <path/to.miz>     # remove the patch

Idempotency: the patcher embeds a marker
    -- CARRIER_GUI_BRIDGE_PATCH_v1
into the mission file. Re-running on an already-patched .miz updates the
embedded bridge contents (so you can iterate on the bridge without manually
unpatching first).

FLAG MAPPING (must match hook + bridge):
   1..8 = TACAN/ICLS/LINK4/ACLS off/on  (handled by bridge)
   10..14 = Lights Off/Auto/Nav/Launch/Recovery (handled by triggers we write)
  100..106 = Wind (handled by bridge)
"""
import argparse
import datetime
import os
import re
import shutil
import sys
import tempfile
import traceback
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
# Look for the bridge file in either layout:
#   dev:  ../Mission/carrier-gui-bridge.lua
#   dist: ./carrier-gui-bridge.lua  (same dir as this script)
_BRIDGE_CANDIDATES = [
    HERE / 'carrier-gui-bridge.lua',
    HERE.parent / 'Mission' / 'carrier-gui-bridge.lua',
]
BRIDGE_PATH = next((p for p in _BRIDGE_CANDIDATES if p.exists()), _BRIDGE_CANDIDATES[0])
MARKER           = '-- CARRIER_GUI_BRIDGE_PATCH_v1'
MARKER_BEGIN     = '-- BEGIN ' + MARKER
MARKER_END       = '-- END '   + MARKER

# (flag, lighting mode, label).  Mode ids are the Mission Editor's own, from
# lightsModes in MissionEditor/modules/me_trigrules.lua:
#   -2 = OFF, -1 = AUTO, 0 = NAVIGATION, 1 = AC LAUNCH, 2 = AC RECOVERY
LIGHTS_FLAGS = [
    (10, -2, 'Off'),
    (11, -1, 'Auto'),
    (12, 0, 'Nav'),
    (13, 1, 'Launch'),
    (14, 2, 'Recovery'),
]

CARRIER_TYPE_PATTERNS = ['CVN', 'Stennis', 'VINSON', 'Forrestal']


# ---------------------------------------------------------------------------
# Mission file editing
# ---------------------------------------------------------------------------
# A .miz "mission" file is Lua data: `mission = { ... }`.  A trigger lives in
# FIVE places that must agree on its index N (this is exactly what the Mission
# Editor writes - see MissionEditor/modules/me_trigrules.lua):
#
#   mission.trigrules[N]        the editor's description (rules, actions, comment)
#   mission.trig.conditions[N]  "return(c_flag_is_true("10") )"
#   mission.trig.actions[N]     "a_clear_flag("10");"  (+ " mission.trig.func[N]=nil;" for ONCE)
#   mission.trig.func[N]        the dispatcher line the game runs every tick
#   mission.trig.flag[N]        true
#
# The game only runs trig.*; the editor only reads trigrules.  The first
# version of this patcher wrote trigrules-shaped tables into whichever
# ["actions"] table came first in the file (trig.actions in an editor-saved
# mission, result.blue.actions in a pydcs one).  Nothing ever ran them, and
# its lighting mode numbers were wrong as well.  This version parses the file
# properly and writes all five places.

COMMENT_PREFIX = 'CarrierGUI: '
COMMENT_BRIDGE = COMMENT_PREFIX + 'load bridge'


class LuaParseError(RuntimeError):
    pass


class Node:
    """One parsed Lua value with its position in the source text."""
    __slots__ = ('kind', 'start', 'end', 'value', 'items', 'close', 'sep_ok')

    def __init__(self, kind, start, end, value=None):
        self.kind, self.start, self.end, self.value = kind, start, end, value
        self.items = None      # tables: list of (key, key_start, node)
        self.close = None      # tables: index of the closing '}'
        self.sep_ok = True     # tables: last entry is followed by a separator

    def get(self, key):
        if self.kind != 'table':
            return None
        for k, _ks, n in self.items:
            if k == key:
                return n
        return None

    def entries(self):
        return self.items if self.kind == 'table' else []

    def py(self):
        """Plain Python value (tables become dicts)."""
        if self.kind == 'table':
            return {k: n.py() for k, _ks, n in self.items}
        return self.value


_WS_RE   = re.compile(r'(?:\s+|--(?!\[=*\[)[^\n]*)*')
_DQ_RE   = re.compile(r'"(?:[^"\\]|\\.)*"', re.S)
_SQ_RE   = re.compile(r"'(?:[^'\\]|\\.)*'", re.S)
_NUM_RE  = re.compile(r'[-+]?(?:0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)')
_LONG_RE = re.compile(r'\[(=*)\[')
_NAME_RE = re.compile(r'[A-Za-z_][A-Za-z0-9_]*')
_ESC_RE  = re.compile(r'\\(\d{1,3}|\r?\n|.)', re.S)
_ESC_MAP = {'n': '\n', 't': '\t', 'r': '\r', 'a': '\a', 'b': '\b', 'f': '\f', 'v': '\v'}


def _unescape(body: str) -> str:
    def rep(m):
        c = m.group(1)
        if c[0].isdigit():
            return chr(int(c))
        if c in ('\n', '\r\n'):
            return '\n'
        return _ESC_MAP.get(c, c)
    return _ESC_RE.sub(rep, body)


def _skip(src: str, pos: int) -> int:
    while True:
        pos = _WS_RE.match(src, pos).end()
        if src.startswith('--', pos):                  # a --[[ long comment ]]
            m = _LONG_RE.match(src, pos + 2)
            close = src.find(']' + m.group(1) + ']', m.end())
            if close < 0:
                raise LuaParseError('unterminated long comment at %d' % pos)
            pos = close + len(m.group(1)) + 2
            continue
        return pos


def _parse_long(src: str, pos: int):
    m = _LONG_RE.match(src, pos)
    if not m:
        return None
    closer = ']' + m.group(1) + ']'
    end = src.find(closer, m.end())
    if end < 0:
        raise LuaParseError('unterminated long string at %d' % pos)
    body = src[m.end():end]
    if body.startswith('\r\n'):
        body = body[2:]
    elif body.startswith('\n'):
        body = body[1:]
    return Node('str', pos, end + len(closer), body)


def parse_value(src: str, pos: int) -> Node:
    pos = _skip(src, pos)
    if pos >= len(src):
        raise LuaParseError('unexpected end of file')
    ch = src[pos]
    if ch == '{':
        node = Node('table', pos, pos)
        node.items = []
        auto = 1
        p = _skip(src, pos + 1)
        while True:
            if p >= len(src):
                raise LuaParseError('unterminated table opened at %d' % pos)
            if src[p] == '}':
                break
            key_start = p
            key = None
            if src[p] == '[' and not _LONG_RE.match(src, p):
                k = parse_value(src, p + 1)
                q = _skip(src, k.end)
                if src[q:q + 1] != ']':
                    raise LuaParseError('expected ] at %d' % q)
                q = _skip(src, q + 1)
                if src[q:q + 1] != '=':
                    raise LuaParseError('expected = at %d' % q)
                key, p = k.value, q + 1
            else:
                m = _NAME_RE.match(src, p)
                if m and m.group(0) not in ('true', 'false', 'nil'):
                    q = _skip(src, m.end())
                    if src[q:q + 1] == '=' and src[q:q + 2] != '==':
                        key, p = m.group(0), q + 1
            if key is None:
                key = auto
                auto += 1
            val = parse_value(src, p)
            node.items.append((key, key_start, val))
            p = _skip(src, val.end)
            if src[p:p + 1] in (',', ';'):
                node.sep_ok = True
                p = _skip(src, p + 1)
            else:
                node.sep_ok = False
        node.close = p
        node.end = p + 1
        return node
    if ch == '"' or ch == "'":
        m = (_DQ_RE if ch == '"' else _SQ_RE).match(src, pos)
        if not m:
            raise LuaParseError('unterminated string at %d' % pos)
        return Node('str', pos, m.end(), _unescape(m.group(0)[1:-1]))
    if ch == '[':
        node = _parse_long(src, pos)
        if node:
            return node
    m = _NUM_RE.match(src, pos)
    if m:
        txt = m.group(0)
        try:
            val = int(txt, 0) if re.fullmatch(r'[-+]?(?:0[xX][0-9a-fA-F]+|\d+)', txt) else float(txt)
        except ValueError:
            val = float(txt)
        return Node('num', pos, m.end(), val)
    m = _NAME_RE.match(src, pos)
    if m and m.group(0) in ('true', 'false', 'nil'):
        return Node('const', pos, m.end(), {'true': True, 'false': False, 'nil': None}[m.group(0)])
    raise LuaParseError('cannot parse a value at %d: %r' % (pos, src[pos:pos + 30]))


def parse_mission(src: str) -> Node:
    m = re.match(r'\s*mission\s*=\s*', src)
    if not m:
        raise RuntimeError('This does not look like a DCS mission file (no "mission = {")')
    root = parse_value(src, m.end())
    if root.kind != 'table':
        raise RuntimeError('mission is not a table')
    return root


# ---- writing Lua ----------------------------------------------------------
def lua_str(s: str) -> str:
    """A double-quoted Lua string literal."""
    out = s.replace('\\', '\\\\').replace('"', '\\"').replace('\r', '\\r').replace('\n', '\\n')
    return '"' + out + '"'


def lua_long(s: str) -> str:
    """A long-bracket Lua string literal ([==[ ... ]==]) holding s exactly."""
    s = s.replace('\r\n', '\n').replace('\r', '\n')
    level = 1
    while (']' + '=' * level + ']') in s or s.endswith(']' + '=' * level):
        level += 1
    eq = '=' * level
    return '[' + eq + '[\n' + s + ']' + eq + ']'       # the newline after [==[ is dropped by Lua


class Raw:
    """A pre-formatted Lua literal."""
    def __init__(self, text):
        self.text = text


def lua_dump(v, ind: str, unit: str) -> str:
    if isinstance(v, Raw):
        return v.text
    if isinstance(v, bool):
        return 'true' if v else 'false'
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return lua_str(v)
    if isinstance(v, dict):
        inner = ind + unit
        parts = []
        for k, x in v.items():
            ks = ('[%d]' % k) if isinstance(k, int) else ('[' + lua_str(k) + ']')
            parts.append(inner + ks + ' = ' + lua_dump(x, inner, unit) + ',\n')
        return '{\n' + ''.join(parts) + ind + '}'
    raise TypeError(type(v))


# ---- what we add ----------------------------------------------------------
def bridge_script_text() -> str:
    src = BRIDGE_PATH.read_text(encoding='utf-8').replace('\r\n', '\n')
    return MARKER_BEGIN + '\n' + src.rstrip('\n') + '\n' + MARKER_END + '\n'


def find_carriers(root: Node):
    """[(unitId, unit name, type)] for every carrier in the mission."""
    found = []
    coal = root.get('coalition')
    for _side, _ks, side in (coal.entries() if coal else []):
        countries = side.get('country')
        for _c, _ks2, country in (countries.entries() if countries else []):
            ship = country.get('ship')
            groups = ship.get('group') if ship else None
            for _g, _ks3, group in (groups.entries() if groups else []):
                units = group.get('units')
                for _u, _ks4, unit in (units.entries() if units else []):
                    u = unit.py() if unit.kind == 'table' else {}
                    typ = str(u.get('type', ''))
                    if any(p.lower() in typ.lower() for p in CARRIER_TYPE_PATTERNS) and isinstance(u.get('unitId'), int):
                        found.append((u['unitId'], str(u.get('name', '')), typ))
    return found


def build_triggers(carriers):
    """The triggers to add, as (comment, kind, rule, actions).
    kind is 'triggerOnce' or 'triggerFront'."""
    trigs = [(
        COMMENT_BRIDGE, 'triggerOnce',
        {'predicate': 'c_time_after', 'seconds': 1},
        [{'predicate': 'a_do_script', 'text': Raw(lua_long(bridge_script_text()))}],
    )]
    for flag, mode, label in LIGHTS_FLAGS:
        if not carriers:
            break
        acts = [{'predicate': 'a_set_carrier_illumination_mode', 'unit': uid, 'lightsMode': mode}
                for uid, _n, _t in carriers]
        acts.append({'predicate': 'a_clear_flag', 'flag': str(flag)})
        trigs.append((COMMENT_PREFIX + 'Lights ' + label, 'triggerFront',
                      {'predicate': 'c_flag_is_true', 'flag': str(flag)}, acts))
    return trigs


def _action_code(a) -> str:
    p = a['predicate']
    if p == 'a_do_script':
        return 'a_do_script(' + a['text'].text + ')'
    if p == 'a_set_carrier_illumination_mode':
        return 'a_set_carrier_illumination_mode(%d, %d)' % (a['unit'], a['lightsMode'])
    if p == 'a_clear_flag':
        return 'a_clear_flag(' + lua_str(a['flag']) + ')'
    raise ValueError(p)


def render_trigger(idx: int, trig):
    """The five Lua values for trigger number idx, exactly as the editor writes them."""
    comment, kind, rule, actions = trig
    if rule['predicate'] == 'c_time_after':
        cond = 'return(c_time_after(%d) )' % rule['seconds']
    else:
        cond = 'return(c_flag_is_true(' + lua_str(rule['flag']) + ') )'
    code = ''.join(_action_code(a) + ';' for a in actions)
    if kind == 'triggerOnce':
        code += ' mission.trig.func[%d]=nil;' % idx
        func = 'if mission.trig.conditions[%d]() then mission.trig.actions[%d]() end' % (idx, idx)
    else:
        func = ('if mission.trig.conditions[%d]() then if not mission.trig.flag[%d] then '
                'mission.trig.actions[%d](); mission.trig.flag[%d] = true;end; else '
                'mission.trig.flag[%d] = false; end;') % (idx, idx, idx, idx, idx)
    rule_tbl = {
        'rules': {1: dict(rule)},
        'comment': comment,
        'eventlist': '',
        'predicate': kind,
        'actions': {i + 1: dict(a) for i, a in enumerate(actions)},
        'colorItem': '0xff8800ff',
    }
    return {
        'trigrules': rule_tbl,
        'conditions': cond,
        'actions': Raw(lua_long(code)) if '\n' in code else code,
        'func': func,
        'flag': True,
    }


TRIG_PARTS = ('conditions', 'actions', 'func', 'flag')


def _tables(root: Node):
    trig, rules = root.get('trig'), root.get('trigrules')
    if trig is None or trig.kind != 'table':
        raise RuntimeError('mission has no ["trig"] table - open and save it once in the Mission Editor')
    if rules is None or rules.kind != 'table':
        raise RuntimeError('mission has no ["trigrules"] table - open and save it once in the Mission Editor')
    out = {'trigrules': rules}
    for name in TRIG_PARTS:
        t = trig.get(name)
        if t is None or t.kind != 'table':
            raise RuntimeError('mission.trig has no ["%s"] table - open and save it once in the Mission Editor' % name)
        out[name] = t
    return out


def _entry_span(src: str, key_start: int, node: Node):
    """The whole source lines of one `[k] = value,` entry."""
    s = key_start
    while s > 0 and src[s - 1] in ' \t':
        s -= 1
    if s > 0 and src[s - 1] != '\n':
        s = key_start
    e = node.end
    m = re.compile(r'[ \t]*[,;]?[ \t]*(?:--[^\n]*)?\n?').match(src, e)
    return s, m.end()


def _apply(src: str, edits) -> str:
    for start, end, text in sorted(edits, key=lambda x: (x[0], x[1]), reverse=True):
        src = src[:start] + text + src[end:]
    return src


_LEGACY_RE = re.compile(r'\n {12}\[\d+\] =\n {12}(?=\{\n {16}\["rules"\] =\n)')


def strip_legacy_patch(src: str) -> str:
    """Remove what the first patcher version inserted: trigger-rule tables,
    always written with a 12-space indent, in a table that is not trigrules."""
    edits = []
    for m in _LEGACY_RE.finditer(src):
        try:
            node = parse_value(src, m.end())
        except LuaParseError:
            continue
        comment = node.get('comment')
        if comment is not None and str(comment.value).startswith(COMMENT_PREFIX):
            _s, e = _entry_span(src, m.start() + 1, node)
            edits.append((m.start() + 1, e, ''))
    return _apply(src, edits)


def our_indices(tabs):
    """Indices of the triggers this patcher owns, by their comment."""
    idx = {}
    for k, _ks, n in tabs['trigrules'].entries():
        c = n.get('comment') if n.kind == 'table' else None
        if isinstance(k, int) and c is not None and str(c.value).startswith(COMMENT_PREFIX):
            idx[k] = str(c.value)
    return idx


def strip_patch(src: str):
    """Remove our triggers.  Returns (new source, how many were removed)."""
    src = strip_legacy_patch(src)
    root = parse_mission(src)
    tabs = _tables(root)
    mine = our_indices(tabs)
    if not mine:
        return src, 0
    top = max([k for k, _ks, _n in tabs['trigrules'].entries() if isinstance(k, int)] or [0])
    if sorted(mine) != list(range(top - len(mine) + 1, top + 1)):
        raise RuntimeError(
            'Triggers were added after the CarrierGUI ones, so they cannot be removed '
            'automatically. Delete the "CarrierGUI: ..." triggers in the Mission Editor, '
            'or restore the .miz.bak.')
    edits = []
    for name, t in tabs.items():
        for k, ks, n in t.entries():
            if k in mine:
                s, e = _entry_span(src, ks, n)
                edits.append((s, e, ''))
    return _apply(src, edits), len(mine)


def patch_mission_lua(mission_src: str, report=None) -> str:
    """Add (or refresh) the bridge-load trigger and the deck-lights triggers."""
    say = report or (lambda _m: None)
    src, removed = strip_patch(mission_src)
    if removed:
        say('  replaced %d existing CarrierGUI triggers' % removed)
    root = parse_mission(src)
    tabs = _tables(root)
    carriers = find_carriers(root)
    if carriers:
        say('  carriers: ' + ', '.join('%s (%s, unit %d)' % (n, t, u) for u, n, t in carriers))
    else:
        say('  no carrier found in this mission - deck-lights triggers skipped')
    next_idx = 1
    for t in tabs.values():
        for k, _ks, _n in t.entries():
            if isinstance(k, int) and k >= next_idx:
                next_idx = k + 1
    edits = []
    blocks = {name: [] for name in tabs}
    for trig in build_triggers(carriers):
        parts = render_trigger(next_idx, trig)
        for name in tabs:
            blocks[name].append((next_idx, parts[name]))
        next_idx += 1
    for name, t in tabs.items():
        line_start = src.rfind('\n', 0, t.close) + 1
        base = src[line_start:t.close]
        own_line = base.strip() == ''
        if not own_line:
            base = ''
        unit = '\t' if '\t' in base else '    '
        ind = base + unit
        text = ''.join(ind + '[%d] = ' % i + lua_dump(v, ind, unit) + ',\n' for i, v in blocks[name])
        if t.items and not t.sep_ok:
            last = t.items[-1][2]
            edits.append((last.end, last.end, ','))
        if own_line:
            edits.append((line_start, line_start, text))
        else:
            edits.append((t.close, t.close, '\n' + text))
    return _apply(src, edits)


def verify_mission_lua(src: str):
    """Re-parse a patched mission and check our triggers are complete.
    Returns (ok, list of problems, list of our trigger comments)."""
    problems = []
    try:
        root = parse_mission(src)
        tabs = _tables(root)
    except Exception as e:                    # noqa: BLE001 - report anything
        return False, ['mission does not parse: %s' % e], []
    mine = our_indices(tabs)
    if COMMENT_BRIDGE not in mine.values():
        problems.append('bridge-load trigger missing from trigrules')
    for i, comment in sorted(mine.items()):
        for name in TRIG_PARTS:
            n = tabs[name].get(i)
            want = 'const' if name == 'flag' else 'str'
            if n is None or n.kind != want:
                problems.append('%s: mission.trig.%s[%d] missing' % (comment, name, i))
        f = tabs['func'].get(i)
        if f is not None and f.kind == 'str' and ('conditions[%d]' % i) not in f.value:
            problems.append('%s: func[%d] points at another trigger' % (comment, i))
    if _LEGACY_RE.search(src) and strip_legacy_patch(src) != src:
        problems.append('old-format CarrierGUI entries are still present')
    return (not problems), problems, [c for _i, c in sorted(mine.items())]


# ---------------------------------------------------------------------------
# .miz zip plumbing
# ---------------------------------------------------------------------------
def _open_patchlog(miz_path: Path):
    """
    Open a sibling text log file next to the .miz so silent failures stop
    being silent. We dump everything we know to it as we go. The .bat
    pauses on exit, but if a tester closes the window before reading,
    the log still has the info.
    """
    log_path = miz_path.with_name(miz_path.stem + '-patchlog.txt')
    try:
        f = open(log_path, 'w', encoding='utf-8')
        f.write(f'CarrierGUI patcher log\n')
        f.write(f'  when:   {datetime.datetime.now().isoformat()}\n')
        f.write(f'  miz:    {miz_path.resolve()}\n')
        try:
            f.write(f'  size:   {miz_path.stat().st_size} bytes\n')
        except OSError as e:
            f.write(f'  size:   <stat failed: {e}>\n')
        f.write(f'  bridge: {BRIDGE_PATH}\n')
        f.write(f'  bridge exists: {BRIDGE_PATH.exists()}\n')
        f.write(f'  python: {sys.version}\n')
        f.write(f'  cwd:    {os.getcwd()}\n')
        f.write('\n')
        return f, log_path
    except OSError:
        # If we can't write next to the .miz (read-only / OneDrive locked /
        # whatever), fall back to silent log so the patch can still proceed.
        return None, None


def _verify_patch(miz_path: Path):
    """Re-open the patched .miz and check our triggers are complete."""
    try:
        with zipfile.ZipFile(miz_path) as z:
            data = z.read('mission').decode('utf-8')
    except Exception as e:                    # noqa: BLE001
        return False, ['cannot re-open the patched .miz: %s' % e], []
    return verify_mission_lua(data)


def patch_miz(miz_path: Path) -> None:
    log, log_path = _open_patchlog(miz_path)
    def L(msg=''):
        print(msg)
        if log:
            log.write(msg + '\n')
            log.flush()

    try:
        if not miz_path.exists():
            raise FileNotFoundError(miz_path)
        if not BRIDGE_PATH.exists():
            raise FileNotFoundError(
                f'Bridge file missing: {BRIDGE_PATH}. '
                'Patcher\\carrier-gui-bridge.lua must sit next to patch_miz.py.')

        L(f'  input:  {miz_path.resolve()}')
        L(f'  size:   {miz_path.stat().st_size} bytes')

        backup = miz_path.with_suffix(miz_path.suffix + '.bak')
        if not backup.exists():
            shutil.copy2(miz_path, backup)
            L(f'  backup -> {backup.name}')
        else:
            L(f'  backup already present ({backup.name}) — not overwriting')

        tmpdir = Path(tempfile.mkdtemp(prefix='carriergui_'))
        try:
            with zipfile.ZipFile(miz_path, 'r') as zin:
                zin.extractall(tmpdir)

            mission_file = tmpdir / 'mission'
            if not mission_file.exists():
                # Some unusual .miz tools may name the mission file
                # differently or nest it; surface what's in there.
                found = [str(p.relative_to(tmpdir)) for p in tmpdir.rglob('*') if p.is_file()]
                raise RuntimeError(
                    f"No `mission` file inside this .miz. Contents were: "
                    f"{', '.join(found) if found else '(empty)'}")
            L(f'  mission size before: {mission_file.stat().st_size} bytes')

            src = mission_file.read_bytes().decode('utf-8')
            new_src = patch_mission_lua(src, L)
            mission_file.write_bytes(new_src.encode('utf-8'))
            L(f'  mission size after:  {mission_file.stat().st_size} bytes')

            # Stale ME-resource bridge refresh.  If a mission designer ever
            # added the bridge MANUALLY in the Mission Editor (DO SCRIPT FILE
            # trigger), the .miz carries a frozen copy of that era's bridge
            # under l10n/<lang>/carrier-gui-bridge.lua.  At mission start that
            # trigger fires BEFORE our appended ones, its old bridge sets the
            # __CARRIER_GUI_BRIDGE_LOADED guard, and our fresh embedded bridge
            # no-ops.  The old bridge silently wins on every flight.
            # Fix: overwrite any such resource with the current bridge — then
            # whichever copy runs first, it's the same current code.
            bridge_src_bytes = BRIDGE_PATH.read_bytes()
            for stale in tmpdir.rglob('carrier-gui-bridge.lua'):
                rel = stale.relative_to(tmpdir)
                stale.write_bytes(bridge_src_bytes)
                L(f'  refreshed stale ME-resource bridge: {rel}')

            tmp_out = miz_path.with_suffix('.miz.tmp')
            with zipfile.ZipFile(tmp_out, 'w', zipfile.ZIP_DEFLATED) as zout:
                for root, _dirs, files in os.walk(tmpdir):
                    for f in files:
                        full = Path(root) / f
                        rel  = full.relative_to(tmpdir)
                        zout.write(full, str(rel).replace('\\', '/'))
            os.replace(tmp_out, miz_path)
            L(f'  rewrote {miz_path.name} ({miz_path.stat().st_size} bytes)')
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)

        # Self-validate: re-open the .miz and check every trigger is complete.
        ok, problems, ours = _verify_patch(miz_path)
        L(f'  verify: {len(ours)} CarrierGUI triggers in the patched mission')
        for c in ours:
            L(f'    - {c}')
        if not ok:
            for pr in problems:
                L(f'  !! {pr}')
            L('  !! VERIFY FAILED - restoring from backup.')
            shutil.copy2(backup, miz_path)
            L(f'  restored {miz_path.name} from {backup.name}')
            raise RuntimeError(
                'Post-patch verify failed: ' + '; '.join(problems) +
                '. Backup restored; the .miz is back to its original state.')
        print(f'  patched: {miz_path.name}  (verified OK)')
        if log:
            log.write(f'\nRESULT: SUCCESS\n')
            log.close()
            print(f'  log:    {log_path.name}')
    except Exception:
        # Make sure the exception's traceback ends up in the log file.
        if log:
            log.write('\nTRACEBACK:\n')
            log.write(traceback.format_exc())
            log.write('\nRESULT: FAILED\n')
            log.close()
            print(f'  log written to: {log_path.name}')
        raise


def revert_miz(miz_path: Path) -> None:
    if not miz_path.exists():
        raise FileNotFoundError(miz_path)
    tmpdir = Path(tempfile.mkdtemp(prefix='carriergui_revert_'))
    try:
        with zipfile.ZipFile(miz_path, 'r') as zin:
            zin.extractall(tmpdir)
        mission_file = tmpdir / 'mission'
        if not mission_file.exists():
            raise RuntimeError(f'No `mission` file inside {miz_path}')
        # Read as bytes to preserve original line endings (DCS missions
        # use LF; text-mode I/O on Windows would translate to CRLF).
        src = mission_file.read_bytes().decode('utf-8')
        new_src, _n = strip_patch(src)
        if src == new_src:
            print(f'  nothing to revert in {miz_path.name}')
            return
        mission_file.write_bytes(new_src.encode('utf-8'))

        tmp_out = miz_path.with_suffix('.miz.tmp')
        with zipfile.ZipFile(tmp_out, 'w', zipfile.ZIP_DEFLATED) as zout:
            for root, _dirs, files in os.walk(tmpdir):
                for f in files:
                    full = Path(root) / f
                    rel  = full.relative_to(tmpdir)
                    zout.write(full, str(rel).replace('\\', '/'))
        os.replace(tmp_out, miz_path)
        print(f'  reverted: {miz_path.name}')
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument('miz', help='Path to .miz mission file (or multiple)', nargs='+')
    ap.add_argument('--revert', action='store_true', help='Remove the patch')
    args = ap.parse_args()

    rc = 0
    for path in args.miz:
        p = Path(path)
        print(f'\n[{p.name}]')
        try:
            if args.revert:
                revert_miz(p)
            else:
                patch_miz(p)
        except Exception as e:
            print(f'  ERROR: {e}')
            rc = 1
    return rc


if __name__ == '__main__':
    sys.exit(main())
