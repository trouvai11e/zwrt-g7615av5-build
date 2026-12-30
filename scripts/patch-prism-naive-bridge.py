#!/usr/bin/env python3
"""Patch upstream luci-app-prism (prism-ctl and init.d/prism) to bridge native naive outbounds."""

from pathlib import Path
import subprocess
import sys

MARKER = "PRISM_NAIVE_BRIDGE_PATCHED"

SINGBOX_SUPPORTS_NAIVE_FUNC = """
# PRISM_NAIVE_BRIDGE_PATCHED
singbox_supports_naive() {
\tlocal bin="${1:-}" out="" sig="" bkey="" cache_file="" cached_sig="" cached_res="" has_nv="0"
\t[ -n "$bin" ] && [ -x "$bin" ] || return 1
\tbkey="$(core_cache_key "$bin")"
\tcache_file="$RUNTIME_DIR/core_nv_${bkey}.cache"
\tsig="${bin}|$(LC_ALL=C ls -Lln -- "$bin" 2>/dev/null | awk 'NR == 1 { print $5":"$6":"$7":"$8; exit }' || true)"
\tif [ -s "$cache_file" ]; then
\t\tcached_sig="$(sed -n '1p' "$cache_file" 2>/dev/null || true)"
\t\tcached_res="$(sed -n '2p' "$cache_file" 2>/dev/null || true)"
\t\tif [ "$cached_sig" = "$sig" ]; then
\t\t\t[ "$cached_res" = "1" ]
\t\t\treturn $?
\t\tfi
\tfi
\tout="$(MIHOMO_NO_HW_SEC=1 SINGBOX_NO_HW_SEC=1 PRISM_NO_HW_SEC=1 "$bin" version 2>/dev/null || true)"
\tif printf '%s\\n' "$out" | grep -Eq '^Tags:.*with_naive_outbound'; then
\t\thas_nv="1"
\tfi
\tmkdir -p "$RUNTIME_DIR"
\tprintf '%s\\n%s\\n' "$sig" "$has_nv" > "${cache_file}.tmp.$$" 2>/dev/null && \\
\t\tmv -f "${cache_file}.tmp.$$" "$cache_file" 2>/dev/null || true
\t[ "$has_nv" = "1" ]
}
"""

PREPARE_BRIDGE_BLOCK = """\tlocal eff_src_profile="$src_profile" naive_src="" naive_hosts="" naive_bridge_dir="" naive_avail=0 naive_bridge_tool="${PRISM_BRIDGE_TOOL:-/usr/libexec/prism/naive-bridge.uc}" _nb_host="" _nb_en="" _nb_url="" _nb_nl='
'
\t[ -n "$core_bin" ] || core_bin="$(resolve_core_bin_for_type singbox 2>/dev/null || true)"
\tif [ -r "$naive_bridge_tool" ] && ! singbox_supports_naive "$core_bin"; then
\t\tnaive_src="${dst_json}.naive.$$"
\t\tnaive_hosts="${dst_json}.naive-hosts.$$"
\t\t[ "$record_err" = "1" ] && naive_bridge_dir="$RUNTIME_DIR/naive-bridge"
\t\t[ -x /usr/bin/naive ] && naive_avail=1
\t\trm -f "$naive_src" "$naive_hosts"
\t\tif ! (
\t\t\tumask 077
\t\t\tPRISM_PID="$$" \\
\t\t\tPRISM_SRC_PROFILE="$src_profile" \\
\t\t\tPRISM_BRIDGE_DST_PROFILE="$naive_src" \\
\t\t\tPRISM_NAIVE_BRIDGE_DIR="$naive_bridge_dir" \\
\t\t\tPRISM_NAIVE_HOSTS_OUT="$naive_hosts" \\
\t\t\tPRISM_NAIVE_AVAILABLE="$naive_avail" \\
\t\t\tucode "$naive_bridge_tool"
\t\t); then
\t\t\trm -f "$naive_src" "$naive_hosts"
\t\t\t[ "$record_err" = "1" ] && set_last_error "naive outbound bridge synthesis failed"
\t\t\treturn 1
\t\tfi
\t\tif [ -s "$naive_src" ]; then
\t\t\teff_src_profile="$naive_src"
\t\t\t[ "$record_err" = "1" ] && log_msg "bridged native naive outbound(s) to local /usr/bin/naive SOCKS5 listener(s)"
\t\tfi
\t\tif [ -s "$naive_hosts" ]; then
\t\t\twhile IFS= read -r _nb_host || [ -n "$_nb_host" ]; do
\t\t\t\t[ -n "$_nb_host" ] && fake_flt_nl="${fake_flt_nl:+${fake_flt_nl}${_nb_nl}}${_nb_host}"
\t\t\tdone < "$naive_hosts"
\t\tfi
\telif [ "$record_err" = "1" ]; then
\t\trm -rf "$RUNTIME_DIR/naive-bridge"
\tfi
\tif [ -f /etc/config/naive_backup ]; then
\t\t_nb_en="$(uci -q get naive_backup.main.enabled 2>/dev/null || echo 1)"
\t\t_nb_url="$(uci -q get naive_backup.main.proxy 2>/dev/null || true)"
\t\tif [ "$_nb_en" = "1" ]; then
\t\t\tcase "$_nb_url" in
\t\t\t\thttps://?*)
\t\t\t\t\t_nb_host="${_nb_url#https://}"
\t\t\t\t\t_nb_host="${_nb_host%%/*}"
\t\t\t\t\t_nb_host="${_nb_host%%\\?*}"
\t\t\t\t\t_nb_host="${_nb_host%%#*}"
\t\t\t\t\t_nb_host="${_nb_host##*@}"
\t\t\t\t\tcase "$_nb_host" in
\t\t\t\t\t\t\\[*\\]*) _nb_host="" ;;
\t\t\t\t\t\t*:*) _nb_host="${_nb_host%%:*}" ;;
\t\t\t\t\tesac
\t\t\t\t\tcase "$_nb_host" in
\t\t\t\t\t\t''|*[!A-Za-z0-9._-]*) ;;
\t\t\t\t\t\t*[A-Za-z]*) fake_flt_nl="${fake_flt_nl:+${fake_flt_nl}${_nb_nl}}${_nb_host}" ;;
\t\t\t\t\tesac
\t\t\t\t\t;;
\t\t\tesac
\t\tfi
\tfi

\tlocal out="${dst_json}.next.$$" """.rstrip(" ")

INIT_NAIVE_START_BLOCK = """\t# PRISM_NAIVE_BRIDGE_PATCHED
\tif [ "$core_type" = "singbox" ] && [ -x /usr/bin/naive ] && [ -d "$RUNTIME_DIR/naive-bridge" ]; then
\t\tlocal _nb_cfg _nb_id
\t\tfor _nb_cfg in "$RUNTIME_DIR"/naive-bridge/*.json; do
\t\t\t[ -s "$_nb_cfg" ] || continue
\t\t\t_nb_id="$(basename "$_nb_cfg" .json)"
\t\t\tprocd_open_instance "naive_bridge_${_nb_id}"
\t\t\tprocd_set_param command /usr/bin/naive "$_nb_cfg"
\t\t\tprocd_set_param file "$_nb_cfg"
\t\t\tprocd_set_param respawn 3600 5 5
\t\t\tprocd_set_param stdout 1
\t\t\tprocd_set_param stderr 1
\t\t\tprocd_close_instance
\t\tdone
\telif [ "$core_type" != "singbox" ]; then
\t\trm -rf "$RUNTIME_DIR/naive-bridge"
\tfi
"""


def replace_once(text: str, old: str, new: str, label: str, path: Path) -> str:
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"{path}: expected 1 match for {label}, found {count}")
    return text.replace(old, new, 1)


def patch_prism_ctl(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        print(f"Already patched: {path}")
        return

    gvisor_end = '\tprintf \'%s\\n%s\\n\' "$sig" "$has_gv" > "${cache_file}.tmp.$$" 2>/dev/null && \\\n\t\tmv -f "${cache_file}.tmp.$$" "$cache_file" 2>/dev/null || true\n\t[ "$has_gv" = "1" ]\n}\n'
    text = replace_once(
        text,
        gvisor_end,
        gvisor_end + SINGBOX_SUPPORTS_NAIVE_FUNC,
        "singbox_supports_gvisor end",
        path,
    )

    out_anchor = '\tlocal out="${dst_json}.next.$$"\n'
    text = replace_once(text, out_anchor, PREPARE_BRIDGE_BLOCK + "\n", "write_runtime_singbox_json_to output line", path)

    src_env = '\t\tPRISM_SRC_PROFILE="$src_profile" \\\n\t\tPRISM_DST_JSON="$out" \\'
    text = replace_once(
        text,
        src_env,
        '\t\tPRISM_SRC_PROFILE="$eff_src_profile" \\\n\t\tPRISM_DST_JSON="$out" \\',
        "PRISM_SRC_PROFILE invocation",
        path,
    )

    fail_cleanup = '\t\trm -f "$out"\n\t\tSYNTH_JSON_ERR='
    text = replace_once(
        text,
        fail_cleanup,
        '\t\trm -f "$out" ${naive_src:+"$naive_src"} ${naive_hosts:+"$naive_hosts"}\n\t\tSYNTH_JSON_ERR=',
        "synth failure cleanup",
        path,
    )

    success_mv = '\tmv -f "$out" "$dst_json"\n\tif [ "$record_err" = "1" ]; then'
    text = replace_once(
        text,
        success_mv,
        '\t[ -n "$naive_src$naive_hosts" ] && rm -f ${naive_src:+"$naive_src"} ${naive_hosts:+"$naive_hosts"}\n\tmv -f "$out" "$dst_json"\n\tif [ "$record_err" = "1" ]; then',
        "synth success cleanup",
        path,
    )

    path.write_text(text, encoding="utf-8", newline="\n")
    print(f"Patched: {path}")


def patch_init_prism(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        print(f"Already patched: {path}")
        return

    disabled_block = '\tif [ "$enabled" -ne 1 ]; then\n\t\t"$PROG_CTL" down >/dev/null 2>&1 || true\n\t\treturn 0\n\tfi\n'
    text = replace_once(
        text,
        disabled_block,
        '\tif [ "$enabled" -ne 1 ]; then\n\t\trm -rf "$RUNTIME_DIR/naive-bridge"\n\t\t"$PROG_CTL" down >/dev/null 2>&1 || true\n\t\treturn 0\n\tfi\n',
        "disabled block in start_service",
        path,
    )

    close_inst = '\tprocd_set_param stderr 1\n\tprocd_close_instance\n'
    text = replace_once(
        text,
        close_inst,
        close_inst + "\n" + INIT_NAIVE_START_BLOCK,
        "procd_close_instance in start_service",
        path,
    )

    stopped_block = 'service_stopped() {\n\twait_core_stopped\n\t"$PROG_CTL" flush-mem >/dev/null 2>&1 || true\n'
    text = replace_once(
        text,
        stopped_block,
        'service_stopped() {\n\twait_core_stopped\n\trm -rf "$RUNTIME_DIR/naive-bridge"\n\t"$PROG_CTL" flush-mem >/dev/null 2>&1 || true\n',
        "service_stopped block",
        path,
    )

    path.write_text(text, encoding="utf-8", newline="\n")
    print(f"Patched: {path}")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <zwrt-root>", file=sys.stderr)
        return 1
    root = Path(sys.argv[1])
    prism_ctl = root / "package/fxfall/luci-app-prism/root/usr/libexec/prism/prism-ctl"
    init_prism = root / "package/fxfall/luci-app-prism/root/etc/init.d/prism"

    for p in (prism_ctl, init_prism):
        if not p.is_file():
            print(f"ERROR: missing target file: {p}", file=sys.stderr)
            return 1

    patch_prism_ctl(prism_ctl)
    patch_init_prism(init_prism)

    for p in (prism_ctl, init_prism):
        subprocess.run(["sh", "-n", str(p)], check=True)
    print("Syntax checks passed for patched prism-ctl and init.d/prism")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
