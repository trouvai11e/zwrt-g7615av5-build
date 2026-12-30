#!/usr/bin/env bash
# Test scripts/smoke-test-naive.py positive, occupied-port, early-exit, and timeout cases.
set -euo pipefail

repo_root=$(pwd)
SMOKE="$repo_root/scripts/smoke-test-naive.py"

PYTHONDONTWRITEBYTECODE=1 python3 - "$SMOKE" <<'PY'
import errno
import os
import socket
import subprocess
import sys
import tempfile
import textwrap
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
        import json, os, signal, socket, sys, time
        from pathlib import Path
        Path({str(ok_pid_file)!r}).write_text(str(os.getpid()))
        cfg = json.loads(Path(sys.argv[1]).read_text())
        addr = cfg["listen"].removeprefix("socks://")
        host, port_s = addr.rsplit(":", 1)
        time.sleep(0.3)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((host, int(port_s)))
        srv.listen(4)
        def bye(*_):
            srv.close()
            sys.exit(0)
        signal.signal(signal.SIGTERM, bye)
        while True:
            conn, _ = srv.accept()
            data = conn.recv(3)
            if data == b"\\x05\\x01\\x00":
                conn.sendall(b"\\x05\\x00")
            conn.close()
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
