"""Standalone helper tests. Only synthetic CLIs and an isolated home directory."""
import json
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import claude_standby as standby


SESSION = "aaaa0000-1111-4222-8333-444444444444"
PRIMARY = "term_first00000"
BACKUP = "term_spare00000"
NAME = "Test session"


def terminal(key):
    return dict(id=key, title=NAME, status="running", initialCwd=str(Path.cwd()),
                hostId="host_local", environmentId="env_test", threadId="thr_here", createdAt=100)


def agent(pid):
    return dict(kind="interactive", name=NAME, pid=pid, sessionId=SESSION, cwd=str(Path.cwd()), startedAt=101)


class StandbyTests(unittest.TestCase):
    def test_refuses_mixed_scopes_and_reused_ids(self):
        first, second = terminal(PRIMARY), terminal(BACKUP)
        for bad in [dict(threadId="thr_wrong"), dict(hostId="host_wrong"), dict(initialCwd="/"),
                    dict(id=PRIMARY), dict(status="exited"), dict(environmentId="env_other")]:
            with patch.object(standby, "read_json", side_effect=[first, {**second, **bad}]):
                with self.assertRaises(standby.Stop):
                    standby.pin("bb", PRIMARY, BACKUP, NAME)
        with patch.object(standby, "read_json", return_value={"sessions": [first, second]}):
            self.assertFalse(standby.check_terminals("bb", first, second))
        with patch.object(standby, "read_json", return_value={"sessions": [{**second, "createdAt": 999}]}):
            with self.assertRaises(standby.Stop):
                standby.check_terminals("bb", first, second)

    def test_does_not_guess_the_session(self):
        first = terminal(PRIMARY)
        self.assertEqual(standby.identify([agent(10)], NAME, first), (SESSION, 10))
        for agents in [[], [agent(10), agent(11)], [{**agent(10), "cwd": "/"}], [{**agent(10), "kind": "background"}]]:
            with self.assertRaises(standby.Stop):
                standby.identify(agents, NAME, first)
        for current in [agent(22), {**agent(22), "name": "Renamed"}, {**agent(22), "sessionId": "other"}]:
            with self.assertRaises(standby.Stop):
                standby.resume_arguments([current], NAME, SESSION, False, True)

    def test_exact_conversation_or_pristine_prompt(self):
        for recorded, available, flag in [(True, True, "--resume"), (False, True, "--resume"),
                                           (False, False, "--session-id")]:
            self.assertEqual(standby.resume_arguments([], NAME, SESSION, recorded, available),
                             ["--permission-mode", "manual", "--name", NAME, flag, SESSION])
        with self.assertRaises(standby.Stop):
            standby.resume_arguments([], NAME, SESSION, True, False)

    @patch.object(standby.time, "sleep")
    def test_loss_of_bb_connectivity_never_promotes_a_terminal(self, sleep):
        pair = ("bb", terminal(PRIMARY), terminal(BACKUP))
        with patch.object(standby, "check_terminals", side_effect=[OSError(), False, True]) as verify:
            standby.wait_for_terminal(*pair)
            self.assertEqual(verify.call_count, 3)
        with patch.object(standby, "check_terminals", side_effect=OSError()):
            with self.assertRaises(standby.Stop):
                standby.wait_for_terminal(*pair)

    @unittest.skipUnless(hasattr(select, "kqueue"), "Uses the macOS process exit event")
    def test_foreground_handoff_ignores_queued_input_and_blocks_a_second_standby(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            fixtures = root / ".claude" / "projects" / "test"
            fixtures.mkdir(parents=True)
            original = subprocess.Popen(["/bin/sleep", "45"])
            self.addCleanup(original.wait)
            self.addCleanup(original.terminate)
            (root / "metadata").write_text(json.dumps(
                {"first": terminal(PRIMARY), "second": terminal(BACKUP), "agent": agent(original.pid)}))
            for binary in ("bb", "claude"):
                (root / binary).write_text(STUB)
                (root / binary).chmod(0o700)
            running = set()

            def start():
                pid, fd = pty.fork()
                if pid == 0:
                    os.execve(sys.executable, [sys.executable, "-IB", standby.__file__,
                              "--after", PRIMARY, "--name", NAME],
                              {"HOME": folder, "PATH": folder + ":/usr/bin:/bin", "BB_TERMINAL_SESSION_ID": BACKUP})
                running.add((pid, fd))
                return pid, fd

            def expect(fd, needle):
                output = b""
                deadline = time.monotonic() + 12
                while needle not in output and time.monotonic() < deadline:
                    if select.select([fd], [], [], 0.25)[0]:
                        try:
                            chunk = os.read(fd, 4096)
                        except OSError:
                            break
                        if not chunk:
                            break
                        output += chunk
                self.assertIn(needle, output)

            try:
                _, first = start()
                expect(first, b"Standby ready")
                _, other = start()
                expect(other, b"already a standby")
                os.write(first, b"never-submit-this\n")
                self.assertFalse((root / "launched").exists())
                (fixtures / (SESSION + ".jsonl")).touch()
                (root / "ended").touch()
                original.terminate()
                original.wait(timeout=3)
                expect(first, b"Interactive prompt")
                os.write(first, b"expected\n")
                expect(first, b"reconnection paused")
                self.assertEqual(json.loads((root / "launched").read_text()),
                                 ["--permission-mode", "manual", "--name", NAME, "--resume", SESSION])
                self.assertEqual((root / "response").read_text(), "expected")
            finally:
                for pid, fd in running:
                    os.close(fd)
                    if not os.waitpid(pid, os.WNOHANG)[0]:
                        try:
                            os.kill(pid, signal.SIGTERM)
                        except ProcessLookupError:
                            pass
                        os.waitpid(pid, 0)


STUB = '''#!/usr/bin/python3 -I
from pathlib import Path
import json, os, sys
root = Path.home()
data = json.loads((root / "metadata").read_text())
ended = (root / "ended").exists()
args = sys.argv[1:]
if args[:2] == ["terminal", "show"]:
    print(json.dumps(data["first" if args[2] == data["first"]["id"] else "second"]))
elif args[:2] == ["terminal", "list"]:
    print(json.dumps({"sessions": [data["second"]] if ended else [data["first"],data["second"]]}))
elif args == ["agents", "--json"]:
    print(json.dumps([] if ended else [data["agent"]]))
else:
    assert os.tcgetpgrp(0) == os.getpgrp() and ended
    (root / "launched").write_text(json.dumps(args))
    (root / "response").write_text(input("Interactive prompt > "))
'''


if __name__ == "__main__":
    unittest.main()
