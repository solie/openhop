"""macOS counterparts of the Windows plumbing: launchd instead of Scheduled Tasks, a PATH block in ~/.zshrc
instead of the registry, and `open` / osascript instead of `startfile` / PowerShell.

Only what the pywebview app needs to run and to start itself at login. The keeper and guard run as ordinary
background processes owned by the app (they hold the same locks as on Windows); the shell installer can still
promote them to launchd jobs.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

from ouc_common import BIN_DIR, DEST_DIR, SCRIPTS_DIR, append_log

HOME = Path.home()
LAUNCH_AGENTS = HOME / "Library" / "LaunchAgents"
GUI_LABEL = "cfd.openhop.app"
GUI_PLIST = LAUNCH_AGENTS / f"{GUI_LABEL}.plist"
LOG = DEST_DIR / "logs" / "macos.log"

_PATH_BEGIN = "# >>> openhop >>>"
_PATH_END = "# <<< openhop <<<"
_RC_FILES = (HOME / ".zshrc", HOME / ".bash_profile", HOME / ".profile")


def _log(msg: str) -> None:
    append_log(LOG, msg)


def python_exe() -> str:
    return sys.executable


def app_command() -> list[str]:
    """Command that starts this app hidden in the tray."""
    if getattr(sys, "frozen", False):
        return [sys.executable, "--tray"]
    return [sys.executable, str(Path(__file__).resolve().parent / "openhop_app.py"), "--tray"]


# ------------------------------------------------------------------------------------------------ shell PATH
def _path_block() -> str:
    return (f"{_PATH_BEGIN}\n"
            "# openhop: puts its wrappers before the real opencode. openhop.cfd\n"
            f'case ":$PATH:" in *":{BIN_DIR}:"*) ;; *) export PATH="{BIN_DIR}:$PATH" ;; esac\n'
            f"{_PATH_END}\n")


def _strip_block(text: str) -> str:
    out, skip = [], False
    for line in text.splitlines(keepends=True):
        if line.strip() == _PATH_BEGIN:
            skip = True
            continue
        if skip and line.strip() == _PATH_END:
            skip = False
            continue
        if not skip:
            out.append(line)
    return "".join(out)


def update_shell_path(add: bool) -> bool:
    ok = True
    for f in _RC_FILES:
        if not f.is_file() and not add:
            continue
        try:
            old = f.read_text(encoding="utf-8") if f.is_file() else ""
            new = _strip_block(old)
            if add:
                new = (new.rstrip("\n") + "\n\n" if new.strip() else "") + _path_block()
            if new != old:
                f.write_text(new, encoding="utf-8")
        except Exception as exc:
            ok = False
            _log(f"PATH update in {f} failed: {exc}")
    return ok


def shell_path_has_bin() -> bool:
    try:
        return _PATH_BEGIN in (HOME / ".zshrc").read_text(encoding="utf-8")
    except Exception:
        return False


# ------------------------------------------------------------------------------------------------ shims
def write_shims() -> None:
    """POSIX wrappers in the app's bin folder; the UI and the shell installer share this layout."""
    py = shlex.quote(python_exe())
    s = lambda f: shlex.quote(str(SCRIPTS_DIR / f))  # noqa: E731
    app = shlex.quote(str(Path(__file__).resolve().parent / "openhop_app.py"))
    shims = {
        "opencode": f"exec {py} {s('zen_lane.py')} \"$@\"",
        "opencode-desktop": f"exec {py} {s('zen_lane.py')} --ouc-desktop \"$@\"",
        "openhop": f"exec {py} {app} \"$@\"",
        "openhop-hop": f"exec {py} {s('zen_hop.py')} \"$@\"",
        "openhop-doctor": f"exec {py} {s('doctor.py')} \"$@\"",
        "openhop-keeper": f"exec {py} {s('warp_keeper.py')} \"$@\"",
        "openhop-guard": f"exec {py} {s('zen_guard.py')} \"$@\"",
    }
    BIN_DIR.mkdir(parents=True, exist_ok=True)
    for name, line in shims.items():
        p = BIN_DIR / name
        p.write_text(f"#!/bin/sh\n# openhop (openhop.cfd)\n{line}\n", encoding="utf-8")
        p.chmod(0o755)


# ------------------------------------------------------------------------------------------------ launchd
def _launchctl(*args: str, sudo: bool = False, timeout: float = 10.0) -> subprocess.CompletedProcess:
    cmd = ["launchctl", *args]
    if sudo:
        cmd = ["sudo", "-n", *cmd]
    try:
        return subprocess.run(cmd, capture_output=True, text=True, errors="replace",
                              timeout=timeout, stdin=subprocess.DEVNULL)
    except Exception as exc:
        return subprocess.CompletedProcess(cmd, 127, "", str(exc))


def _plist(kind: str) -> str:
    desc = "keeps the connection healthy and runs the local proxy" if kind == "keeper" \
        else "watches for the free limit and resumes the chat"
    script = SCRIPTS_DIR / ("warp_keeper.py" if kind == "keeper" else "zen_guard.py")
    args = "\n".join(f"    <string>{x}</string>" for x in (python_exe(), str(script)))
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>cfd.openhop.{kind}</string>
  <key>ProgramArguments</key><array>
{args}
  </array>
  <key>WorkingDirectory</key><string>{SCRIPTS_DIR}</string>
  <key>EnvironmentVariables</key><dict><key>PYTHONUNBUFFERED</key><string>1</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>15</integer>
  <key>StandardOutPath</key><string>{DEST_DIR / "logs" / (kind + ".out")}</string>
  <key>StandardErrorPath</key><string>{DEST_DIR / "logs" / (kind + ".err")}</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>_openhop</key><string>{desc}</string>
</dict></plist>
"""


def _plist_file(kind: str) -> Path:
    if kind == "keeper":
        return Path("/Library/LaunchDaemons/cfd.openhop.keeper.plist")
    return HOME / "Library" / "LaunchAgents" / "cfd.openhop.guard.plist"


def service_installed(kind: str) -> bool:
    return _plist_file(kind).is_file()


def service_current(kind: str) -> bool:
    """True only when the installed job runs this build's worker, not one left by an older install."""
    try:
        text = _plist_file(kind).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False
    script = "warp_keeper.py" if kind == "keeper" else "zen_guard.py"
    return str(SCRIPTS_DIR / script) in text


def service_loaded(kind: str) -> bool:
    label = f"cfd.openhop.{kind}"
    if kind == "keeper":
        return _launchctl("print", f"system/{label}", timeout=5.0).returncode == 0
    return _launchctl("print", f"gui/{os.getuid()}/{label}", timeout=5.0).returncode == 0


def service_running(kind: str) -> bool:
    return service_current(kind) and (service_installed(kind) or service_loaded(kind))


def start_service(kind: str) -> bool:
    label = f"cfd.openhop.{kind}"
    if kind == "keeper":
        return _launchctl("kickstart", f"system/{label}", sudo=True).returncode == 0
    return _launchctl("kickstart", f"gui/{os.getuid()}/{label}").returncode == 0


def stop_service(kind: str) -> None:
    label = f"cfd.openhop.{kind}"
    if kind == "keeper":
        _launchctl("bootout", f"system/{label}", sudo=True)
    else:
        _launchctl("bootout", f"gui/{os.getuid()}/{label}")


def install_services() -> bool:
    """Write both launchd jobs. The keeper one needs root, so it is only attempted when sudo is already cached."""
    try:
        for kind in ("keeper", "guard"):
            target = (Path("/Library/LaunchDaemons") if kind == "keeper" else LAUNCH_AGENTS) / \
                     f"cfd.openhop.{kind}.plist"
            tmp = Path("/tmp") / f"cfd.openhop.{kind}.plist"
            tmp.write_text(_plist(kind), encoding="utf-8")
            if kind == "keeper":
                _launchctl("bootout", "system/cfd.openhop.keeper", sudo=True)
                res = subprocess.run(["sudo", "-n", "install", "-m", "644", str(tmp), str(target)],
                                     capture_output=True, timeout=15)
                if res.returncode != 0:
                    return False
                _launchctl("bootstrap", "system", str(target), sudo=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(tmp, target)
                _launchctl("bootout", f"gui/{os.getuid()}/cfd.openhop.guard")
                _launchctl("bootstrap", f"gui/{os.getuid()}", str(target))
            tmp.unlink(missing_ok=True)
        return True
    except Exception as exc:
        _log(f"installing launchd jobs failed: {exc}")
        return False


# ------------------------------------------------------------------------------------------------ autostart (app in the tray)
def autostart_enabled() -> bool:
    return GUI_PLIST.is_file()


def set_autostart(enable: bool) -> bool:
    try:
        if enable:
            LAUNCH_AGENTS.mkdir(parents=True, exist_ok=True)
            args = "\n".join(f"    <string>{x}</string>" for x in app_command())
            GUI_PLIST.write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>{GUI_LABEL}</string>
  <key>ProgramArguments</key><array>
{args}
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><false/>
  <key>ThrottleInterval</key><integer>10</integer>
</dict></plist>
""", encoding="utf-8")
            _launchctl("bootout", f"gui/{os.getuid()}/{GUI_LABEL}")
        else:
            _launchctl("bootout", f"gui/{os.getuid()}/{GUI_LABEL}")
            GUI_PLIST.unlink(missing_ok=True)
        return True
    except Exception as exc:
        _log(f"autostart change failed: {exc}")
        return False


# ------------------------------------------------------------------------------------------------ desktop helpers
def open_path(path: str) -> bool:
    try:
        subprocess.Popen(["open", path], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except Exception:
        return False


def open_terminal(argv: list[str], title: str = "OpenCode (openhop)") -> bool:
    """Open Terminal.app running argv (quoted for AppleScript)."""
    command = " ".join(shlex.quote(a) for a in argv)
    script = (f'tell application "Terminal"\n'
              f'  activate\n'
              f'  do script "{command.replace(chr(92), chr(92) * 2).replace(chr(34), chr(92) + chr(34))}"\n'
              f'end tell')
    try:
        subprocess.Popen(["osascript", "-e", script], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except Exception:
        return False


def notify(title: str, body: str) -> bool:
    t = str(title).replace('"', "'")
    b = str(body).replace('"', "'")
    try:
        subprocess.Popen(["osascript", "-e", f'display notification "{b}" with title "{t}"'],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
        return True
    except Exception:
        return False


def copy_text(text: str) -> bool:
    try:
        subprocess.run(["pbcopy"], input=text, text=True, timeout=3.0)
        return True
    except Exception:
        return False
