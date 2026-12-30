#!/usr/bin/env python3
"""Smoke-test NaiveProxy startup by polling a local SOCKS5 greeting (05 01 00 -> 05 00).

Note: Under default qemu-aarch64, this checks startup and listener binding only;
ZX279133 ARMv8 extension compatibility is enforced statically by check-naive-isa.py.
"""

import argparse
import contextlib
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def free_ports(count: int) -> list[int]:
    # Hold the reservations together so the kernel assigns distinct ports.
    ports = []
    with contextlib.ExitStack() as reservations:
        for _ in range(count):
            sock = reservations.enter_context(socket.socket())
            sock.bind(("127.0.0.1", 0))
            ports.append(sock.getsockname()[1])
    return ports


def prepare_config(args: argparse.Namespace) -> tuple[dict, list[int]]:
    if not args.bridge_config:
        port = args.port or free_ports(1)[0]
        return {"listen": f"socks://127.0.0.1:{port}", "proxy": args.proxy, "log": ""}, [port]

    # Keep the generated listener/proxy mapping and all other bridge options.
    cfg = json.loads(args.bridge_config.read_text(encoding="utf-8"))
    listen = cfg.get("listen") if isinstance(cfg, dict) else None
    many = isinstance(listen, list)
    endpoints = listen if many else [listen]
    if not endpoints or not all(
        isinstance(addr, str) and re.fullmatch(r"socks://127\.0\.0\.1:[0-9]+", addr)
        for addr in endpoints
    ):
        raise ValueError("expected loopback SOCKS5 listeners in bridge config")
    ports = free_ports(len(endpoints))
    urls = [f"socks://127.0.0.1:{port}" for port in ports]
    cfg["listen"] = urls if many else urls[0]
    return cfg, ports


def owns_connection(pid: int, sock: socket.socket) -> bool:
    server_port = sock.getpeername()[1]
    client_port = sock.getsockname()[1]
    if sys.platform != "linux":
        result = subprocess.run(
            ["lsof", "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:ESTABLISHED", "-Fn"],
            capture_output=True, text=True, timeout=2,
        )
        peer = f"n127.0.0.1:{server_port}->127.0.0.1:{client_port}"
        return peer in result.stdout.splitlines()

    # Linux /proc/net/tcp is namespace-wide. Match the server end of this exact
    # connection to an open descriptor of the native process or QEMU user process.
    loopback = int.from_bytes(socket.inet_aton("127.0.0.1"), sys.byteorder)
    server = f"{loopback:08X}:{server_port:04X}"
    client = f"{loopback:08X}:{client_port:04X}"
    with open("/proc/net/tcp", encoding="ascii") as table:
        for line in table:
            fields = line.split()
            if fields[1:4] != [server, client, "01"]:  # ESTABLISHED
                continue
            inode = fields[9]
            if inode == "0":  # The connection is still in the accept queue.
                return False
            for fd in Path(f"/proc/{pid}/fd").iterdir():
                try:
                    if os.readlink(fd) == f"socket:[{inode}]":
                        return True
                except FileNotFoundError:
                    continue  # A descriptor closed during enumeration.
            return False
    return False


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


def check_listener(proc: subprocess.Popen[bytes], port: int, deadline: float) -> None:
    last_err = "no connection"
    while time.monotonic() < deadline:
        rc = proc.poll()
        if rc is not None:
            raise RuntimeError(f"naive exited with code {rc} before handshake on port {port}")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.5) as sock:
                # connect() can succeed before accept(). Wait for ownership on
                # the same connection before sending anything to the responder.
                while True:
                    rc = proc.poll()
                    if rc is not None:
                        raise RuntimeError(f"naive exited with code {rc} before accepting port {port}")
                    if time.monotonic() >= deadline:
                        raise RuntimeError(f"timed out verifying connection ownership on port {port}")
                    if owns_connection(proc.pid, sock):
                        break
                    time.sleep(0.02)
                sock.settimeout(min(0.5, max(0.01, deadline - time.monotonic())))
                sock.sendall(b"\x05\x01\x00")
                reply = recv_exact(sock, 2)
                if reply != b"\x05\x00":
                    raise RuntimeError(f"unexpected SOCKS5 reply on port {port}: {reply!r}")
                if proc.poll() is not None:
                    raise RuntimeError(f"naive exited with code {proc.returncode} during handshake")
                return
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"cannot verify socket ownership: {exc}") from exc
        except OSError as exc:
            # /proc/<pid>/fd can briefly disappear during exec or child exit.
            # Retry until the deadline, never accepting an unverified reply.
            last_err = str(exc)
        time.sleep(min(0.1, max(0.0, deadline - time.monotonic())))
    raise RuntimeError(f"timed out waiting for SOCKS5 handshake on port {port} ({last_err})")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qemu", default="", help="Optional QEMU user emulator binary")
    parser.add_argument("--timeout", type=float, default=15.0, help="Handshake timeout in seconds")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--bridge-config", type=Path, help="Test a generated bridge JSON on free ports")
    source.add_argument("--port", type=int, default=0, help="Local TCP port (0 = pick free port)")
    parser.add_argument("--proxy", default="https://127.0.0.1:443", help="Dummy upstream proxy URL")
    parser.add_argument("binary", help="Path to naive binary")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("--port must be between 0 and 65535")
    return args


def main() -> int:
    args = parse_args()
    try:
        cfg, ports = prepare_config(args)
    except (OSError, ValueError) as exc:
        print(f"ERROR: cannot prepare smoke test: {exc}", file=sys.stderr)
        return 1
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
        cfg_path.write_text(json.dumps(cfg) + "\n", encoding="utf-8")
        cmd.append(str(cfg_path))
        start = time.monotonic()
        deadline = start + args.timeout

        with log_path.open("wb") as log_fh:
            try:
                proc = subprocess.Popen(cmd, stdout=log_fh, stderr=subprocess.STDOUT)
                for port in ports:
                    check_listener(proc, port, deadline)
                elapsed = time.monotonic() - start
                print(f"PASS: naive SOCKS5 handshake (05 00) on ports {ports} in {elapsed:.2f}s")
                return 0
            except (RuntimeError, OSError) as exc:
                print(f"ERROR: {exc}", file=sys.stderr)
                dump_log(log_path)
                return 1
            finally:
                stop_process(proc)


if __name__ == "__main__":
    raise SystemExit(main())
