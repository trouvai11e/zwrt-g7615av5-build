#!/usr/bin/env python3
"""Smoke-test NaiveProxy startup by polling a local SOCKS5 greeting (05 01 00 -> 05 00).

Note: Under default qemu-aarch64, this checks startup and listener binding only;
ZX279133 ARMv8 extension compatibility is enforced statically by check-naive-isa.py.
"""

import argparse
import json
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def alloc_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def stop_process(proc: subprocess.Popen[bytes] | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def dump_log(log_path: Path) -> None:
    if not log_path.is_file():
        return
    content = log_path.read_text(encoding="utf-8", errors="replace").strip()
    if content:
        print("--- naive log ---", file=sys.stderr)
        print(content, file=sys.stderr)
        print("-----------------", file=sys.stderr)


def recv_exact(sock: socket.socket, count: int) -> bytes:
    buf = bytearray()
    while len(buf) < count:
        chunk = sock.recv(count - len(buf))
        if not chunk:
            break
        buf.extend(chunk)
    return bytes(buf)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qemu", default="", help="Optional QEMU user emulator binary")
    parser.add_argument("--timeout", type=float, default=15.0, help="Handshake timeout in seconds")
    parser.add_argument("--port", type=int, default=0, help="Local TCP port (0 = pick free port)")
    parser.add_argument("--proxy", default="https://127.0.0.1:443", help="Dummy upstream proxy URL")
    parser.add_argument("binary", help="Path to naive binary")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    port = args.port if args.port > 0 else alloc_free_port()
    cmd = ([args.qemu] if args.qemu else []) + [args.binary]
    proc: subprocess.Popen[bytes] | None = None

    def handle_signal(signum: int, _frame: object) -> None:
        stop_process(proc)
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    with tempfile.TemporaryDirectory(prefix="naive-smoke-") as td:
        td_path = Path(td)
        cfg_path = td_path / "naive.json"
        log_path = td_path / "naive.log"
        cfg_path.write_text(
            json.dumps(
                {
                    "listen": f"socks://127.0.0.1:{port}",
                    "proxy": args.proxy,
                    "log": "",
                }
            )
            + "\n",
            encoding="utf-8",
        )
        cmd.append(str(cfg_path))
        start = time.monotonic()
        deadline = start + args.timeout
        last_err = "no attempt completed"

        with log_path.open("wb") as log_fh:
            try:
                proc = subprocess.Popen(cmd, stdout=log_fh, stderr=subprocess.STDOUT)
                while True:
                    rc = proc.poll()
                    if rc is not None:
                        log_fh.flush()
                        print(
                            f"ERROR: naive exited prematurely with code {rc} before SOCKS5 handshake",
                            file=sys.stderr,
                        )
                        dump_log(log_path)
                        return 1

                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        break

                    try:
                        with socket.create_connection(
                            ("127.0.0.1", port), timeout=min(0.5, remaining)
                        ) as sock:
                            sock.settimeout(min(0.5, max(0.1, deadline - time.monotonic())))
                            sock.sendall(b"\x05\x01\x00")
                            reply = recv_exact(sock, 2)
                            if reply == b"\x05\x00":
                                rc = proc.poll()
                                if rc is not None:
                                    log_fh.flush()
                                    print(
                                        f"ERROR: naive exited with code {rc} during SOCKS5 handshake",
                                        file=sys.stderr,
                                    )
                                    dump_log(log_path)
                                    return 1
                                elapsed = time.monotonic() - start
                                print(
                                    f"PASS: naive SOCKS5 handshake (05 00) on 127.0.0.1:{port} "
                                    f"in {elapsed:.2f}s"
                                )
                                return 0
                            last_err = f"unexpected SOCKS5 reply: {reply!r}"
                    except OSError as exc:
                        last_err = str(exc)

                    pause = min(0.1, max(0.0, deadline - time.monotonic()))
                    if pause > 0:
                        time.sleep(pause)

                log_fh.flush()
                rc = proc.poll()
                if rc is not None:
                    print(
                        f"ERROR: naive exited with code {rc} before SOCKS5 handshake",
                        file=sys.stderr,
                    )
                else:
                    print(
                        f"ERROR: timed out after {args.timeout:.1f}s waiting for SOCKS5 handshake "
                        f"on 127.0.0.1:{port} ({last_err})",
                        file=sys.stderr,
                    )
                dump_log(log_path)
                return 1
            finally:
                stop_process(proc)


if __name__ == "__main__":
    raise SystemExit(main())
