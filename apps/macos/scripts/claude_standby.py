#!/usr/bin/python3 -I
"""A foreground standby in a second bb thread terminal on the Claude host."""

import argparse
from contextlib import closing
import errno
import fcntl
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess
import sys
import termios
import time
from uuid import UUID


class Stop(Exception):
    """A condition where automatic recovery would be ambiguous or unsafe."""


def read_json(*args):
    """Only CLI metadata. Never ask for terminal output or session content."""
    result = subprocess.run(args, check=True, timeout=15, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return json.loads(result.stdout)


def terminal_id(value):
    if not re.fullmatch(r"term_[a-z0-9]{10}", value or ""):
        raise Stop("Run this inside a second bb terminal in the same thread.")
    return value


def pin(bb, original, own, name):
    first, second = (read_json(bb, "terminal", "show", key, "--json") for key in (original, own))
    for item, key in [(first, original), (second, own)]:
        if (item.get("id") != key or item.get("status") != "running"
                or not isinstance(item.get("createdAt"), int)
                or Path(item["initialCwd"]).resolve() != Path.cwd()):
            raise Stop("Both terminals must be running in this project.")
    for field, prefix in [("hostId", "host_"), ("threadId", "thr_"), ("environmentId", "env_")]:
        if first.get(field) != second.get(field) or not re.fullmatch(prefix + "[a-z0-9]+", first.get(field) or ""):
            raise Stop("The terminals must share a Mac, thread and environment.")
    title = first["title"]
    if (original == own or not name.strip() or not name.isprintable() or name.startswith("-")
            or len(name) > 80 or not (title == name or title.endswith(" " + name))):
        raise Stop("Check the named Claude terminal and the standby terminal IDs.")
    return first, second


def identify(agents, name, primary):
    matches = [item for item in agents if item.get("kind") == "interactive"
               and item.get("name") == name and Path(item["cwd"]).resolve() == Path.cwd()]
    if len(matches) != 1:
        raise Stop("Give the running Claude conversation a unique name in this project.")
    agent = matches[0]
    if (not isinstance(agent["pid"], int) or agent["pid"] <= 1
            or agent["startedAt"] < primary["createdAt"] - 5000):
        raise Stop("The Claude process predates the linked terminal.")
    return str(UUID(agent["sessionId"])), agent["pid"]


def wait_for_exit(pid):
    # macOS reports process exit without reading the terminal or repeatedly
    # waking a laptop. A process that already ended is rechecked below.
    with closing(select.kqueue()) as queue:
        event = select.kevent(pid, filter=select.KQ_FILTER_PROC,
                              flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                              fflags=select.KQ_NOTE_EXIT)
        try:
            events = queue.control([event], 1, None)
        except ProcessLookupError:
            return
        if not events or (events[0].flags & select.KQ_EV_ERROR and events[0].data != errno.ESRCH):
            raise Stop("Couldn’t verify that the original Claude process stopped.")


def has_history(session):
    # Test for an exact filename only. Never inspect or copy conversation text.
    projects = Path.home() / ".claude" / "projects"
    return any((directory / (session + ".jsonl")).is_file() for directory in projects.iterdir()
               if directory.is_dir())


def check_terminals(bb, primary, standby):
    rows = read_json(bb, "terminal", "list", "--thread", primary["threadId"], "--json")["sessions"]
    current = [r for r in rows if r["id"] == standby["id"]]
    fields = ("createdAt", "threadId", "environmentId", "hostId", "initialCwd")
    if (len(current) != 1 or current[0]["status"] != "running"
            or any(current[0].get(field) != standby[field] for field in fields)):
        raise Stop("The standby terminal changed. Link the project again.")
    for row in rows:
        if row["id"] == primary["id"]:
            if any(row.get(field) != primary[field] for field in fields):
                raise Stop("The original terminal was replaced.")
            return row["status"] == "exited"
    return True


def wait_for_terminal(bb, primary, standby):
    # A transient loss of bb connectivity must never count as an exit.
    # Allow time for the host to recover and report the exact pinned pair.
    for delay in (2, 3, 5, 10, 20, 30):
        time.sleep(delay)
        try:
            if check_terminals(bb, primary, standby):
                return
        except (subprocess.SubprocessError, OSError):
            continue
    raise Stop("Couldn’t confirm the original terminal ended. No second session was started.")


def resume_arguments(agents, name, session, recorded, available):
    for item in agents:
        if (str(item.get("sessionId", "")).lower() == session
                or (item.get("name") == name and Path(item["cwd"]).resolve() == Path.cwd())):
            raise Stop("A matching Claude process is already running. Use that terminal.")
    if recorded and not available:
        raise Stop("The saved conversation is unavailable. Check Claude Code on this Mac.")
    return ["--permission-mode", "manual", "--name", name,
            "--resume" if available else "--session-id", session]


def supervise(bb, claude, primary, standby, name):
    session, pid = identify(read_json(claude, "agents", "--json"), name, primary)
    folder = Path.home() / "Library" / "Caches" / "LimitLifeboat" / "Standby"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    # The lock is released by the OS if this terminal is closed or crashes.
    fd = os.open(folder / (session + ".lock"), os.O_CREAT | os.O_NOFOLLOW | os.O_RDWR, 0o600)
    with os.fdopen(fd, "r+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Stop("There’s already a standby for this conversation.")
        recorded = has_history(session)
        print(f"\033]0;Standby · {name}\007", end="")
        print("Standby ready. Keep using the original terminal. Ctrl-C stops standby.", flush=True)
        wait_for_exit(pid)
        while True:
            wait_for_terminal(bb, primary, standby)
            available = has_history(session)
            args = resume_arguments(read_json(claude, "agents", "--json"), name, session, recorded, available)
            recorded = available
            if not available:
                print("No saved messages. Reopening the empty Claude prompt with its original ID.", flush=True)
            # Keep Claude in the foreground process group. Only Claude reads
            # input. Ctrl-C should reach the interactive CLI normally.
            if os.tcgetpgrp(0) != os.getpgrp():
                raise Stop("This terminal is no longer in the foreground.")
            # Never submit text typed into the idle standby as a prompt.
            termios.tcflush(0, termios.TCIFLUSH)
            started = time.monotonic()
            previous = signal.signal(signal.SIGINT, lambda *_: None)
            try:
                result = subprocess.run([claude, *args])
            finally:
                signal.signal(signal.SIGINT, previous)
            if result.returncode in (-signal.SIGHUP, -signal.SIGINT, -signal.SIGTERM):
                return
            if time.monotonic() - started < 30:
                raise Stop("Claude exited shortly after startup. Automatic reconnection paused.")
            print("Claude ended. Press Ctrl-C within five seconds to stop reconnection.", flush=True)
            time.sleep(3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--after", required=True, help="running bb terminal ID")
    parser.add_argument("--name", required=True, help="unique name of the active Claude session")
    options = parser.parse_args()
    if not sys.stdin.isatty() or not sys.stdout.isatty() or os.tcgetpgrp(0) != os.getpgrp():
        raise Stop("Use an interactive foreground bb terminal on the project Mac.")
    if any(os.getenv(key) for key in ("CLAUDE_CONFIG_DIR", "CLAUDE_SECURESTORAGE_CONFIG_DIR",
                                     "CLAUDE_CODE_CUSTOM_OAUTH_URL", "CLAUDE_CODE_OAUTH_TOKEN",
                                     "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL")):
        raise Stop("Use the default local Claude configuration without authentication overrides.")
    bb, claude = shutil.which("bb"), shutil.which("claude")
    if not bb or not claude or not Path(bb).is_absolute() or not Path(claude).is_absolute():
        raise Stop("Install bb and Claude Code on the project Mac.")
    original = terminal_id(options.after)
    own = terminal_id(os.getenv("BB_TERMINAL_SESSION_ID"))
    first, second = pin(bb, original, own, options.name)
    supervise(bb, claude, first, second, options.name)


if __name__ == "__main__":
    try:
        main()
    except Stop as error:
        sys.exit(str(error))
    except KeyboardInterrupt:
        sys.exit(0)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, subprocess.SubprocessError):
        sys.exit("Couldn’t verify the local Claude session or bb connection. No automatic retry.")
