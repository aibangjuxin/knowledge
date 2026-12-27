#!/usr/bin/env python3
"""Live token usage of a pi session.

Session file resolution (first hit wins):
  1. $PI_SESSION_FILE        exact file, set when run inside a pi pane
  2. $PI_PANEL_SESSION_FILE  exact file, set by the Rex pi-usage plugin
  3. $PI_PANEL_CWD           newest session whose cwd is at or under that dir
  4. newest *.jsonl under $PI_CODING_AGENT_DIR/sessions

Options:
  --once            print once and exit
  --no-clear        don't clear the screen between refreshes
  --no-keys         don't watch the keyboard (no q / Ctrl+Q to quit)
  --interval N      refresh every N seconds (default 2)
  --no-quota        don't show the MiniMax quota section
  --quota-interval N  re-fetch the quota every N seconds (default 30)

Keys (when stdin is a terminal): q, Ctrl+Q or Esc quit the panel.
"""
import glob
import json
import os
import select
import shutil
import subprocess
import sys
import termios
import threading
import time
import urllib.error
import urllib.request

BOLD = "\033[1m"
DIM = "\033[2m"
RESET = "\033[0m"
CYAN = "\033[36m"

WIDTH = 44


def agent_dir():
    return os.environ.get("PI_CODING_AGENT_DIR") or os.path.expanduser("~/.pi/agent")


def session_cwd(path):
    """The cwd recorded in the first line of a pi session file."""
    try:
        with open(path, "r", errors="replace") as fh:
            first = fh.readline()
        d = json.loads(first)
        if d.get("type") == "session" and d.get("cwd"):
            return d["cwd"]
    except Exception:
        pass
    return None


def session_id(path):
    """The session id recorded in the first line of a pi session file."""
    try:
        with open(path, "r", errors="replace") as fh:
            first = fh.readline()
        d = json.loads(first)
        if d.get("type") == "session" and d.get("id"):
            return d["id"]
    except Exception:
        pass
    return None


def find_session_file():
    for key in ("PI_SESSION_FILE", "PI_PANEL_SESSION_FILE"):
        f = os.environ.get(key)
        if f and os.path.exists(f):
            return f, key

    root = os.path.join(agent_dir(), "sessions")
    cands = glob.glob(os.path.join(root, "**", "*.jsonl"), recursive=True)
    if not cands:
        return None, "none"

    want = os.environ.get("PI_PANEL_CWD")
    if want:
        want = os.path.normpath(want)
        prefix = want.rstrip("/") + "/"
        matches = []
        for p in cands:
            cwd = session_cwd(p)
            if not cwd:
                continue
            cwd = os.path.normpath(cwd)
            if cwd == want or cwd.startswith(prefix):
                matches.append(p)
        if matches:
            return max(matches, key=lambda p: os.path.getmtime(p)), "cwd"

    return max(cands, key=lambda p: os.path.getmtime(p)), "newest"


def scan(path):
    tot = {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0}
    cost = 0.0
    cost_from_provider = False
    ctx = 0
    calls = 0
    model = None
    provider = None
    last_ts = None
    with open(path, "r", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                d = json.loads(line)
            except Exception:
                continue
            ts = d.get("timestamp")
            if ts:
                last_ts = ts
            msg = d.get("message") or {}
            u = msg.get("usage")
            if not isinstance(u, dict):
                continue
            calls += 1
            for k in tot:
                tot[k] += int(u.get(k) or 0)
            c = u.get("cost") or {}
            cost += float(c.get("total") or 0.0)
            cost_from_provider = cost_from_provider or bool(c.get("totalFromProvider"))
            ctx = (int(u.get("input") or 0) + int(u.get("cacheRead") or 0)
                   + int(u.get("cacheWrite") or 0))
            model = msg.get("model") or model
            provider = msg.get("provider") or provider
    return {
        "tot": tot, "cost": cost, "cost_from_provider": cost_from_provider,
        "ctx": ctx, "calls": calls, "model": model, "provider": provider,
        "last_ts": last_ts,
    }


def human(n):
    for unit in ("", "K", "M", "B"):
        if n < 1000:
            return f"{n:.0f}{unit}" if unit else f"{n}"
        n /= 1000.0
    return f"{n:.1f}T"


def ago(ts):
    if not ts:
        return "?"
    try:
        t = time.mktime(time.strptime(ts[:19], "%Y-%m-%dT%H:%M:%S")) - time.timezone
        d = max(0, time.time() - t)
    except Exception:
        return ts
    for lim, unit in ((60, "s"), (3600, "m"), (86400, "h")):
        if d < lim:
            return f"{int(d)}{unit}"
    return f"{int(d // 86400)}d"


def render(path, how, s, quota=None):
    tot = s["tot"]
    paid = tot["input"] + tot["output"]
    grand = paid + tot["cacheRead"] + tot["cacheWrite"]
    sid = session_id(path) or os.environ.get("PI_SESSION_ID") or "-"
    out = []
    out.append(f"{BOLD}{CYAN}pi token usage{RESET} {DIM}{sid[:8]}{RESET}")
    out.append(f"{DIM}updated {ago(s['last_ts'])} ago · via {how}{RESET}")
    out.append("-" * WIDTH)
    out.append(f"  {BOLD}context{RESET}          {human(s['ctx']):>9} tok")
    out.append(f"  {BOLD}api calls{RESET}        {s['calls']:>9}")
    out.append("-" * WIDTH)
    out.append(f"  {BOLD}paid (in+out){RESET}     {human(paid):>9} tok")
    out.append(f"      input           {human(tot['input']):>9}")
    out.append(f"      output          {human(tot['output']):>9}")
    out.append(f"  {BOLD}cache read{RESET}       {human(tot['cacheRead']):>9} tok")
    out.append(f"  {BOLD}cache write{RESET}      {human(tot['cacheWrite']):>9} tok")
    out.append(f"  {BOLD}total sent{RESET}       {human(grand):>9} tok")
    out.append("-" * WIDTH)
    tag = "provider" if s["cost_from_provider"] else "estimated"
    out.append(f"  {BOLD}cost{RESET}              {'$%.4f' % s['cost']:>9} {DIM}{tag}{RESET}")
    if s["model"]:
        out.append(f"  {DIM}model {s['model']}{RESET}")
    if quota:
        out.append("-" * WIDTH)
        out.extend(quota)
    out.append(f"  {DIM}q / ctrl+q 关闭面板{RESET}")
    return "\n".join(out)


# --- MiniMax quota ---------------------------------------------------------

# The panel shows the quota of the one plan that is actually in use: the
# "general" model. Video is a different plan and is skipped on purpose.
#
# Data comes from the same endpoint the mmx CLI uses:
#   GET {resource_url}/v1/token_plan/remains
# with the OAuth access token stored in ~/.mmx/config.json.
#
# The token has a short life, so when the direct call is rejected we hand the
# job over to the mmx CLI, which refreshes the token and writes the new one
# back to the config file. The next poll then works without the CLI again.

# Directories that may hold the mmx CLI (and the node it runs on). The Rex
# shell block starts with a bare PATH, so the CLI is not found by default.
MMX_PATH_HINTS = [
    os.path.expanduser("~/.local/bin"),
    os.path.expanduser("~/.hermes/node/bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
]


def mmx_config_path():
    """Path of the mmx config file."""
    base = os.environ.get("MMX_CONFIG_DIR") or os.path.expanduser("~/.mmx")
    return os.path.join(base, "config.json")


def _augmented_path():
    path = os.environ.get("PATH", "")
    parts = [p for p in path.split(os.pathsep) if p]
    for extra in MMX_PATH_HINTS:
        if extra not in parts and os.path.isdir(extra):
            parts.append(extra)
    return os.pathsep.join(parts)


def mmx_quota_http(timeout=8):
    """Ask the MiniMax quota endpoint directly. Returns the parsed JSON."""
    with open(mmx_config_path(), "r", errors="replace") as fh:
        cfg = json.load(fh)
    oauth = cfg.get("oauth") or {}
    token = oauth.get("access_token")
    base = (oauth.get("resource_url") or "").rstrip("/")
    if not token or not base:
        raise RuntimeError("no minimax credentials in " + mmx_config_path())

    url = base + "/v1/token_plan/remains"
    req = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + token,
        "Content-Type": "application/json",
    })
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        data = json.load(resp)

    base_resp = data.get("base_resp") or {}
    if base_resp.get("status_code"):
        raise RuntimeError(base_resp.get("status_msg") or "quota request failed")
    return data


def mmx_quota_cli(timeout=20):
    """Ask the mmx CLI for the quota. It also refreshes an expired token."""
    env = dict(os.environ)
    env["PATH"] = _augmented_path()
    exe = shutil.which("mmx", path=env["PATH"])
    if not exe:
        raise RuntimeError("mmx CLI not found")
    out = subprocess.run(
        [exe, "quota", "show", "--output", "json"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        timeout=timeout,
    )
    if out.returncode != 0:
        err = out.stderr.decode("utf-8", "replace").strip().splitlines()
        raise RuntimeError(err[-1] if err else "mmx quota failed")
    return json.loads(out.stdout.decode("utf-8", "replace"))


def mmx_quota():
    """Quota JSON, from the API when possible and from the CLI otherwise."""
    try:
        return mmx_quota_http()
    except urllib.error.HTTPError as e:
        if e.code not in (401, 403):
            raise
    except urllib.error.URLError:
        pass
    return mmx_quota_cli()


def _clamp_pct(n):
    return max(0, min(200, int(round(n))))


def _window_label(ms):
    """The length of a quota window: "5h", "1d", "1w"."""
    if not ms:
        return ""
    if ms % 604800000 == 0:
        return "%dw" % (ms // 604800000)
    if ms % 86400000 == 0:
        return "%dd" % (ms // 86400000)
    if ms >= 3600000:
        return "%dh" % int(round(ms / 3600000.0))
    return "%dm" % max(1, int(round(ms / 60000.0)))


def _duration(ms):
    """A short "4h 58m" style countdown."""
    if ms is None:
        return "?"
    ms = int(ms)
    if ms <= 0:
        return "now"
    s = ms // 1000
    if s < 60:
        return "%ds" % s
    m = s // 60
    if m < 60:
        return "%dm" % m
    h = m // 60
    if h < 24:
        return "%dh %dm" % (h, m % 60)
    return "%dd %dh" % (h // 24, h % 24)


def quota_parse(raw):
    """Turn the quota JSON into the few numbers the panel shows."""
    entry = None
    for e in raw.get("model_remains") or []:
        if e.get("model_name") == "general":
            entry = e
            break
    if entry is None:
        return None

    # status 3 means the plan does not include this model.
    if entry.get("current_interval_status") == 3 and entry.get("current_weekly_status") == 3:
        return {"state": "not_in_plan"}

    interval = entry.get("current_interval_remaining_percent")
    weekly = entry.get("current_weekly_remaining_percent")
    boost = entry.get("weekly_boost_permille")

    # The weekly quota carries a boost factor: the CLI shows the boosted
    # number, so the panel shows the same one to stay comparable.
    if weekly is not None:
        factor = (max(0, boost) / 1000.0) if boost is not None else 1.0
        weekly = _clamp_pct(weekly * factor)

    start = entry.get("start_time")
    end = entry.get("end_time")
    window = _window_label(end - start) if start and end else ""

    return {
        "state": "ok",
        "interval_pct": _clamp_pct(interval) if interval is not None else None,
        "weekly_pct": weekly,
        "interval_window": window,
        "interval_reset": _duration(entry.get("remains_time")),
        "weekly_reset": _duration(entry.get("weekly_remains_time")),
    }


class QuotaPoller:
    """Fetches the quota in the background so the panel never waits on it."""

    def __init__(self, interval=30.0):
        self.interval = interval
        self._lock = threading.Lock()
        self._data = None
        self._error = None
        self._updated = None
        self._stop = threading.Event()
        self._thread = None

    def start(self):
        if self._thread is None:
            self._thread = threading.Thread(target=self._run, daemon=True)
            self._thread.start()

    def stop(self):
        self._stop.set()

    def _run(self):
        while not self._stop.is_set():
            try:
                parsed = quota_parse(mmx_quota())
                with self._lock:
                    self._data = parsed
                    self._error = None
                    self._updated = time.time()
            except Exception as e:
                with self._lock:
                    self._error = str(e)
            self._stop.wait(self.interval)

    def wait_for_data(self, timeout=15.0):
        """Block until the first fetch is done (or failed)."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            data, error, _ = self.snapshot()
            if data is not None or error:
                return True
            time.sleep(0.1)
        return False

    def snapshot(self):
        """(data, error, updated_at) - data may be None while loading."""
        with self._lock:
            return self._data, self._error, self._updated


def quota_lines(poller):
    """The quota block of the panel."""
    data, error, updated = poller.snapshot()

    out = ["  " + BOLD + "quota" + RESET + " " + DIM + "minimax general" + RESET]
    if data is None:
        note = "loading..." if not error else "unavailable: " + error
        out.append("      " + DIM + note + RESET)
        return out

    if data.get("state") == "not_in_plan":
        out.append("      " + DIM + "not in plan" + RESET)
        return out

    def row(label, pct, reset):
        if pct is None:
            return "      " + BOLD + label + RESET + " " + DIM + "-" + RESET
        return ("      " + BOLD + label + RESET +
                "  %4d%%" % pct +
                "  " + DIM + "reset " + reset + RESET)

    window = data.get("interval_window") or "window"
    out.append(row(window, data.get("interval_pct"), data.get("interval_reset")))
    out.append(row("weekly", data.get("weekly_pct"), data.get("weekly_reset")))
    if updated:
        age = max(0, int(time.time() - updated))
        out.append("      " + DIM + "quota updated %ds ago" % age + RESET)
    return out


def _tty_setup():
    """Put stdin in cbreak mode so single keys can be read.

    IXON is turned off on purpose: Ctrl+Q is the XOFF flow-control
    character, and with IXON on the terminal driver would swallow it
    (and freeze the panel's output) instead of handing it to us.

    ICANON is off too, so a key reaches us without waiting for Enter, and
    ECHO is off so the key does not show up in the panel's output.

    Returns the previous termios settings, or None when stdin is not a tty.
    """
    try:
        if not sys.stdin.isatty():
            return None
        fd = sys.stdin.fileno()
        old = termios.tcgetattr(fd)
        new = termios.tcgetattr(fd)
        # tcgetattr() returns [iflag, oflag, cflag, lflag, ispeed, ospeed, cc].
        new[0] &= ~(termios.IXON | termios.IXOFF)   # input flags
        new[3] &= ~(termios.ICANON | termios.ECHO)  # local flags
        new[6][termios.VMIN] = 0
        new[6][termios.VTIME] = 0
        termios.tcsetattr(fd, termios.TCSANOW, new)
        return old
    except Exception:
        return None


def _tty_restore(old):
    if not old:
        return
    try:
        termios.tcsetattr(sys.stdin.fileno(), termios.TCSANOW, old)
    except Exception:
        pass


def _wait_key(timeout):
    """Return one key byte if one arrives within timeout, else None.

    Escape sequences (arrow keys and friends) are swallowed; a lone Esc
    is reported so it can quit the panel.
    """
    try:
        ready, _, _ = select.select([sys.stdin], [], [], timeout)
        if not ready:
            return None
        ch = os.read(sys.stdin.fileno(), 1)
    except (OSError, ValueError):
        return None
    if not ch:
        return None
    if ch == b"\x1b":
        ready, _, _ = select.select([sys.stdin], [], [], 0.06)
        if ready:
            try:
                os.read(sys.stdin.fileno(), 32)
            except OSError:
                pass
            return None
        return b"\x1b"
    return ch


def main():
    args = sys.argv[1:]
    once = "--once" in args
    clear = "--no-clear" not in args
    keys = "--no-keys" not in args
    interval = 2.0
    if "--interval" in args:
        try:
            interval = float(args[args.index("--interval") + 1])
        except (IndexError, ValueError):
            pass
    no_quota = "--no-quota" in args
    quota_interval = 30.0
    if "--quota-interval" in args:
        try:
            quota_interval = float(args[args.index("--quota-interval") + 1])
        except (IndexError, ValueError):
            pass

    quota = None
    poller = None
    if not no_quota:
        poller = QuotaPoller(quota_interval)
        poller.start()
        if once:
            # A one-shot run should show real numbers, not "loading...".
            poller.wait_for_data()

    old = _tty_setup() if (keys and not once) else None
    try:
        while True:
            path, how = find_session_file()
            if not path:
                print("pi-usage: no pi session file found")
                return 1
            try:
                s = scan(path)
            except Exception as e:
                print(f"pi-usage: cannot read {path}: {e}")
                return 1
            if clear:
                print("\033[2J\033[H", end="")
            print(render(path, how, s, quota_lines(poller) if poller else None))
            sys.stdout.flush()
            if once:
                return 0
            if not keys:
                time.sleep(interval)
                continue
            # Wait for the next refresh, but wake up early on a key press.
            deadline = time.time() + interval
            while True:
                left = deadline - time.time()
                if left <= 0:
                    break
                ch = _wait_key(min(0.2, left))
                if ch in (b"q", b"Q", b"\x11", b"\x1b"):
                    return 0
    except KeyboardInterrupt:
        return 0
    finally:
        _tty_restore(old)
        if poller:
            poller.stop()


if __name__ == "__main__":
    sys.exit(main())
