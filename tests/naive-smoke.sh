#!/usr/bin/env bash
# Test scripts/smoke-test-naive.py positive, occupied-port, early-exit, and timeout cases.
set -euo pipefail

repo_root=$(pwd)
SMOKE="$repo_root/scripts/smoke-test-naive.py"

PYTHONDONTWRITEBYTECODE=1 python3 - "$SMOKE" <<'PY'
import json
import os
import socket
import socketserver
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
from pathlib import Path

smoke = Path(sys.argv[1])


def is_pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    stat_path = Path(f"/proc/{pid}/stat")
    if stat_path.is_file():
        parts = stat_path.read_text(encoding="ascii", errors="replace").split()
        if len(parts) >= 3 and parts[2] == "Z":
            return False
    return True


def make_mock(path: Path, body: str) -> Path:
    path.write_text("#!/usr/bin/env python3\n" + textwrap.dedent(body), encoding="utf-8")
    path.chmod(0o755)
    return path


with tempfile.TemporaryDirectory(prefix="naive-smoke-test-") as raw_td:
    td = Path(raw_td)

    # 1. Positive case: delayed startup + valid SOCKS5 greeting (05 01 00 -> 05 00).
    ok_pid_file = td / "ok.pid"
    ok_mock = make_mock(
        td / "mock_ok.py",
        f"""
        import json, os, selectors, socket, sys, time
        from pathlib import Path
        Path({str(ok_pid_file)!r}).write_text(str(os.getpid()))
        cfg = json.loads(Path(sys.argv[1]).read_text())
        listeners = cfg["listen"]
        if isinstance(listeners, str):
            listeners = [listeners]
        time.sleep(0.3)
        sel = selectors.DefaultSelector()
        for i, addr in enumerate(listeners):
            host, port_s = addr.removeprefix("socks://").rsplit(":", 1)
            srv = socket.create_server((host, int(port_s)))
            sel.register(srv, selectors.EVENT_READ, i)
        while True:
            for key, _ in sel.select():
                conn, _ = key.fileobj.accept()
                with conn:
                    if conn.recv(3, socket.MSG_WAITALL) == b"\\x05\\x01\\x00":
                        bad = key.data == 1 and cfg.get("extra-headers") == "X-Test: reject"
                        conn.sendall(b"\\x05\\xff" if bad else b"\\x05\\x00")
        """,
    )
    res = subprocess.run(
        [sys.executable, str(smoke), "--timeout", "5", str(ok_mock)],
        text=True,
        capture_output=True,
    )
    assert res.returncode == 0, f"positive case failed:\n{res.stdout}\n{res.stderr}"
    assert "PASS:" in res.stdout, res.stdout
    ok_pid = int(ok_pid_file.read_text().strip())
    assert not is_pid_alive(ok_pid), f"mock_ok pid {ok_pid} still alive after exit"

    # 2. Occupied-port negative case: plain TCP holder blocks port; mock exits 1 after 1.2s.
    holder = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    holder.bind(("127.0.0.1", 0))
    holder.listen(4)
    busy_port = holder.getsockname()[1]
    try:
        busy_mock = make_mock(
            td / "mock_busy.py",
            """
            import sys, time
            time.sleep(1.2)
            print("Failed to listen: Address in use (98)", file=sys.stderr, flush=True)
            sys.exit(1)
            """,
        )
        res = subprocess.run(
            [sys.executable, str(smoke), "--port", str(busy_port), "--timeout", "5", str(busy_mock)],
            text=True,
            capture_output=True,
        )
        assert res.returncode != 0, f"busy-port case unexpectedly passed:\n{res.stdout}"
        assert "Address in use (98)" in res.stderr, res.stderr
    finally:
        holder.close()

    # An unrelated SOCKS5 responder can answer before the child fails to bind.
    class OtherProxy(socketserver.BaseRequestHandler):
        def handle(self):
            if self.request.recv(3, socket.MSG_WAITALL) == b"\x05\x01\x00":
                self.request.sendall(b"\x05\x00")

    with socketserver.TCPServer(("127.0.0.1", 0), OtherProxy) as other:
        worker = threading.Thread(target=other.serve_forever, daemon=True)
        worker.start()
        try:
            with socket.create_connection(other.server_address, timeout=2) as client:
                client.sendall(b"\x05\x01\x00")
                assert client.recv(2) == b"\x05\x00"
            res = subprocess.run(
                [sys.executable, str(smoke), "--port", str(other.server_address[1]),
                 "--timeout", "5", str(busy_mock)],
                text=True, capture_output=True, timeout=10,
            )
            assert res.returncode == 1 and "Address in use" in res.stderr, res
        finally:
            other.shutdown()
            worker.join()

    # Check every listener and leave the original bridge configuration untouched.
    bridge = td / "bridge.json"
    for reject in (False, True):
        cfg = {
            "listen": ["socks://127.0.0.1:10810", "socks://127.0.0.1:10811"],
            "proxy": ["https://a.example.invalid", "https://b.example.invalid"],
            "extra-headers": "X-Test: reject" if reject else "X-Test: ok",
        }
        bridge.write_text(json.dumps(cfg))
        res = subprocess.run(
            [sys.executable, str(smoke), "--bridge-config", str(bridge),
             "--timeout", "3", str(ok_mock)],
            text=True, capture_output=True, timeout=10,
        )
        assert res.returncode == int(reject), res
        if reject:
            assert "unexpected SOCKS5 reply" in res.stderr, res
        assert bridge.read_text() == json.dumps(cfg)
        assert not is_pid_alive(int(ok_pid_file.read_text()))

    # 3. Early-exit negative case: exits immediately with code 132.
    early_mock = make_mock(
        td / "mock_early.py",
        """
        import sys
        print("Illegal instruction", file=sys.stderr, flush=True)
        sys.exit(132)
        """,
    )
    res = subprocess.run(
        [sys.executable, str(smoke), "--timeout", "5", str(early_mock)],
        text=True,
        capture_output=True,
    )
    assert res.returncode != 0, f"early-exit case unexpectedly passed:\n{res.stdout}"
    assert "132" in res.stderr and "Illegal instruction" in res.stderr, res.stderr

    # 4. Timeout + reaping negative case: hangs without binding.
    hang_pid_file = td / "hang.pid"
    hang_mock = make_mock(
        td / "mock_hang.py",
        f"""
        import os, time
        from pathlib import Path
        Path({str(hang_pid_file)!r}).write_text(str(os.getpid()))
        time.sleep(30)
        """,
    )
    res = subprocess.run(
        [sys.executable, str(smoke), "--timeout", "1.0", str(hang_mock)],
        text=True,
        capture_output=True,
    )
    assert res.returncode != 0, f"timeout case unexpectedly passed:\n{res.stdout}"
    assert "timed out" in res.stderr, res.stderr
    for _ in range(20):
        if hang_pid_file.is_file():
            break
        time.sleep(0.05)
    assert hang_pid_file.is_file(), "mock_hang did not write pid file"
    hang_pid = int(hang_pid_file.read_text().strip())
    assert not is_pid_alive(hang_pid), f"mock_hang pid {hang_pid} was not reaped"

print("PASS naive-smoke tests")
PY
