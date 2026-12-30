#!/usr/bin/env bash
# Test automatic bridging of native sing-box "type": "naive" outbounds.
# Optional env vars: UCODE_BIN, SINGBOX_BIN, NAIVE_BIN, QEMU_BIN, PRISM_JSON_UC.
set -euo pipefail

repo_root=$(pwd)
UCODE_BIN=${UCODE_BIN:-ucode}
BRIDGE_UC=${BRIDGE_UC:-$repo_root/files/usr/libexec/prism/naive-bridge.uc}
PRISM_JSON_UC=${PRISM_JSON_UC:-}
SINGBOX_BIN=${SINGBOX_BIN:-}
NAIVE_BIN=${NAIVE_BIN:-}
QEMU_BIN=${QEMU_BIN:-}

if ! command -v "$UCODE_BIN" >/dev/null 2>&1; then
	echo "ERROR: ucode binary not found ($UCODE_BIN)" >&2
	exit 1
fi

run_arm64() {
	if [[ -n $QEMU_BIN ]]; then
		"$QEMU_BIN" "$@"
	else
		"$@"
	fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Build a 13-outbound profile where outbound[12] is a native naive outbound.
python3 - "$tmp/profile13.json" <<'PY'
import json, sys
outbounds = [
    {"type": "selector", "tag": "PROXY", "outbounds": ["naive-node", "anytls-1"], "default": "anytls-1"},
    {"type": "direct", "tag": "direct"},
]
for i in range(1, 11):
    outbounds.append({
        "type": "anytls",
        "tag": f"anytls-{i}",
        "server": f"node{i}.example.invalid",
        "server_port": 443,
        "password": f"pw-{i}",
        "tls": {"enabled": True, "server_name": f"node{i}.example.invalid"},
    })
outbounds.append({
    "type": "naive",
    "tag": "naive-node",
    "server": "198.51.100.10",
    "server_port": 443,
    "username": "u:s/e?r#1",
    "password": "p@ss word,2%3",
    "tls": {"enabled": True, "server_name": "naive.example.invalid"},
})
cfg = {
    "outbounds": outbounds,
    "route": {
        "rules": [{"domain_suffix": ["cn"], "outbound": "direct"}],
        "final": "PROXY",
    },
}
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
PY

# 1. Confirm raw sing-box-zte still reproduces the exact outbound[12] error.
if [[ -n $SINGBOX_BIN ]]; then
	set +e
	raw_err=$(run_arm64 "$SINGBOX_BIN" check -c "$tmp/profile13.json" 2>&1)
	raw_rc=$?
	set -e
	if [[ $raw_rc -eq 0 ]]; then
		echo "ERROR: expected raw sing-box check to fail on naive outbound[12], but it passed" >&2
		exit 1
	fi
	if [[ $raw_err != *"initialize outbound[12]: naive outbound is not included in this build, rebuild with -tags with_naive_outbound"* ]]; then
		echo "ERROR: unexpected raw sing-box error: $raw_err" >&2
		exit 1
	fi
	echo "PASS reproduced exact raw error on outbound[12]"
fi

# 2. Dry-run bridge (empty bridge dir) leaves bridge dir untouched.
mkdir -p "$tmp/bridge"
PRISM_PID=101 \
PRISM_SRC_PROFILE="$tmp/profile13.json" \
PRISM_BRIDGE_DST_PROFILE="$tmp/dry.json" \
PRISM_NAIVE_BRIDGE_DIR="" \
PRISM_NAIVE_HOSTS_OUT="$tmp/dry-hosts.txt" \
PRISM_NAIVE_AVAILABLE=1 \
"$UCODE_BIN" "$BRIDGE_UC"
test -s "$tmp/dry.json"
test -z "$(ls -A "$tmp/bridge")"
grep -qx 'naive.example.invalid' "$tmp/dry-hosts.txt"

# 3. Real bridge writes 0.json with percent-encoded creds and host-resolver-rules.
PRISM_PID=102 \
PRISM_SRC_PROFILE="$tmp/profile13.json" \
PRISM_BRIDGE_DST_PROFILE="$tmp/bridged13.json" \
PRISM_NAIVE_BRIDGE_DIR="$tmp/bridge" \
PRISM_NAIVE_HOSTS_OUT="$tmp/hosts13.txt" \
PRISM_NAIVE_AVAILABLE=1 \
"$UCODE_BIN" "$BRIDGE_UC"
test -s "$tmp/bridged13.json"
test -s "$tmp/bridge/0.json"
python3 - "$tmp/bridged13.json" "$tmp/bridge/0.json" <<'PY'
import json, sys
prof = json.load(open(sys.argv[1]))
b0 = json.load(open(sys.argv[2]))
ob12 = prof["outbounds"][12]
assert ob12 == {
    "type": "socks",
    "tag": "naive-node",
    "server": "127.0.0.1",
    "server_port": 10810,
    "version": "5",
    "network": "tcp",
}, ob12
assert "naive-node" in prof["outbounds"][0]["outbounds"]
assert b0["listen"] == "socks://127.0.0.1:10810", b0
assert b0["proxy"] == "https://u%3As%2Fe%3Fr%231:p%40ss%20word%2C2%253@naive.example.invalid:443", b0
assert b0["host-resolver-rules"] == "MAP naive.example.invalid 198.51.100.10", b0
PY

# 4. Run through prism-json.uc (override=1 and override=0) and real sing-box check.
if [[ -n $PRISM_JSON_UC ]]; then
	for ov in 1 0; do
		out_json="$tmp/synth-ov${ov}.json"
		hosts_nl=$(cat "$tmp/hosts13.txt")
		PRISM_PID=103 \
		PRISM_SRC_PROFILE="$tmp/bridged13.json" \
		PRISM_DST_JSON="$out_json" \
		PRISM_RUNTIME_DIR="$tmp" \
		PRISM_STORAGE_DIR="$tmp" \
		PRISM_OVERRIDE="$ov" \
		PRISM_FAKEIP_FILTER="$hosts_nl" \
		"$UCODE_BIN" "$PRISM_JSON_UC"
		if [[ $ov == 1 ]]; then
			python3 - "$out_json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
rules = cfg["dns"]["rules"]
assert any("naive.example.invalid" in (r.get("domain") or []) and r.get("server") == "dns-direct" for r in rules), rules
PY
		fi
		if [[ -n $SINGBOX_BIN ]]; then
			run_arm64 "$SINGBOX_BIN" check -D "$tmp" -c "$out_json"
		fi
	done
	echo "PASS prism-json.uc synthesis + sing-box check (override=1 and override=0)"
elif [[ -n $SINGBOX_BIN ]]; then
	run_arm64 "$SINGBOX_BIN" check -c "$tmp/bridged13.json"
	echo "PASS bridged sing-box check"
fi

# 5. Start real naive binary on generated single-entry bridge config and verify it stays up.
check_naive_starts() {
	local cfg_file=$1
	[[ -n $NAIVE_BIN ]] || return 0
	run_arm64 "$NAIVE_BIN" "$cfg_file" > "$tmp/naive.log" 2>&1 &
	local pid=$!
	sleep 1
	if ! kill -0 "$pid" 2>/dev/null; then
		echo "ERROR: naive exited prematurely for $cfg_file:" >&2
		cat "$tmp/naive.log" >&2
		exit 1
	fi
	kill "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
}
check_naive_starts "$tmp/bridge/0.json"
[[ -z $NAIVE_BIN ]] || echo "PASS real naive started cleanly on single-entry bridge config"

# 6. Multi-naive profile: grouping, QUIC, extra_headers, concurrency, and pruning unbridgeable entries.
python3 - "$tmp/multi.json" <<'PY'
import json, sys
cfg = {
    "outbounds": [
        {
            "type": "selector",
            "tag": "PROXY",
            "outbounds": ["nv-a", "nv-b", "nv-q", "nv-bad-tls", "nv-bad-detour", "direct"],
            "default": "nv-bad-tls",
        },
        {
            "type": "naive",
            "tag": "nv-a",
            "server": "a.example.invalid",
            "server_port": 443,
            "username": "alice",
            "password": "pwA",
            "tls": {"enabled": True},
        },
        {
            "type": "naive",
            "tag": "nv-b",
            "server": "203.0.113.20",
            "server_port": 8443,
            "username": "bob",
            "password": "pwB",
            "tls": {"enabled": True, "server_name": "b.example.invalid"},
        },
        {
            "type": "naive",
            "tag": "nv-q",
            "server": "q.example.invalid",
            "server_port": 443,
            "quic": True,
            "insecure_concurrency": 2,
            "extra_headers": {"X-Test": "ok\r\ninjected"},
            "tls": {"enabled": True},
        },
        {
            "type": "naive",
            "tag": "nv-bad-tls",
            "server": "notls.example.invalid",
            "server_port": 80,
            "tls": {"enabled": False},
        },
        {
            "type": "naive",
            "tag": "nv-bad-detour",
            "server": "det.example.invalid",
            "server_port": 443,
            "detour": "nv-a",
            "tls": {"enabled": True},
        },
        {"type": "direct", "tag": "direct"},
    ],
    "route": {
        "rules": [{"domain": ["drop.example.invalid"], "outbound": "nv-bad-tls"}],
        "final": "PROXY",
    },
}
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
PY

rm -f "$tmp/multi-hosts.txt" "$tmp/multi-out.json"
PRISM_PID=104 \
PRISM_SRC_PROFILE="$tmp/multi.json" \
PRISM_BRIDGE_DST_PROFILE="$tmp/multi-out.json" \
PRISM_NAIVE_BRIDGE_DIR="$tmp/bridge" \
PRISM_NAIVE_HOSTS_OUT="$tmp/multi-hosts.txt" \
PRISM_NAIVE_AVAILABLE=1 \
"$UCODE_BIN" "$BRIDGE_UC" 2> "$tmp/multi-warn.log"

python3 - "$tmp/multi-out.json" "$tmp/bridge/0.json" "$tmp/bridge/1.json" <<'PY'
import json, sys
prof = json.load(open(sys.argv[1]))
b0 = json.load(open(sys.argv[2]))
b1 = json.load(open(sys.argv[3]))
sel = prof["outbounds"][0]
assert sel["outbounds"] == ["nv-a", "nv-b", "nv-q", "direct"], sel
assert "default" not in sel, sel
assert prof["route"]["rules"] == [], prof["route"]["rules"]
assert b0["listen"] == ["socks://127.0.0.1:10810", "socks://127.0.0.1:10811"], b0
assert b0["proxy"] == ["https://alice:pwA@a.example.invalid:443", "https://bob:pwB@b.example.invalid:8443"], b0
assert b0["host-resolver-rules"] == "MAP b.example.invalid 203.0.113.20", b0
assert b1["listen"] == "socks://127.0.0.1:10812", b1
assert b1["proxy"] == "quic://q.example.invalid:443", b1
assert b1["insecure-concurrency"] == 2, b1
assert "\r" not in b1["extra-headers"].replace("\r\n", "") and b1["extra-headers"] == "X-Test: okinjected", b1
PY
grep -qx 'a.example.invalid' "$tmp/multi-hosts.txt"
grep -qx 'b.example.invalid' "$tmp/multi-hosts.txt"
grep -qx 'q.example.invalid' "$tmp/multi-hosts.txt"
if grep -q '203.0.113.20' "$tmp/multi-hosts.txt"; then exit 1; fi
check_naive_starts "$tmp/bridge/0.json"
check_naive_starts "$tmp/bridge/1.json"
[[ -z $NAIVE_BIN ]] || echo "PASS real naive started cleanly on multi-entry and QUIC/headers bridge configs"

if [[ -n $SINGBOX_BIN ]]; then
	run_arm64 "$SINGBOX_BIN" check -c "$tmp/multi-out.json"
fi

# 7. Missing /usr/bin/naive prunes cleanly and leaves no broken references.
rm -f "$tmp/nonai-out.json"
PRISM_PID=105 \
PRISM_SRC_PROFILE="$tmp/profile13.json" \
PRISM_BRIDGE_DST_PROFILE="$tmp/nonai-out.json" \
PRISM_NAIVE_BRIDGE_DIR="$tmp/bridge" \
PRISM_NAIVE_AVAILABLE=0 \
"$UCODE_BIN" "$BRIDGE_UC" 2> "$tmp/nonai-warn.log"
test -z "$(ls -A "$tmp/bridge")"
if [[ -n $SINGBOX_BIN ]]; then
	run_arm64 "$SINGBOX_BIN" check -c "$tmp/nonai-out.json"
fi

# 8. Switching back to a non-naive profile cleans stale bridge configs.
printf '{"stale":1}\n' > "$tmp/bridge/9.json"
printf '{"outbounds":[{"type":"direct","tag":"direct"}]}\n' > "$tmp/plain.json"
rm -f "$tmp/plain-out.json"
PRISM_PID=106 \
PRISM_SRC_PROFILE="$tmp/plain.json" \
PRISM_BRIDGE_DST_PROFILE="$tmp/plain-out.json" \
PRISM_NAIVE_BRIDGE_DIR="$tmp/bridge" \
PRISM_NAIVE_AVAILABLE=1 \
"$UCODE_BIN" "$BRIDGE_UC"
test ! -e "$tmp/plain-out.json"
test -z "$(ls -A "$tmp/bridge")"

echo "PASS naive-bridge tests"
