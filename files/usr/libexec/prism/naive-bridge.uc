#!/usr/bin/ucode
// SPDX-License-Identifier: MIT
// Bridge native sing-box "type": "naive" outbounds to local /usr/bin/naive
// SOCKS5 listeners when the installed sing-box build lacks with_naive_outbound.

import * as fs from 'fs';

const MAX_GROUPS = 4;
const MAX_PORTS = 50;

function trim_str(s) {
	if (type(s) != 'string')
		return '';
	return replace(replace(s, /^[ \t\r\n]+/, ''), /[ \t\r\n]+$/, '');
}

function add_unique_str(arr, val) {
	if (type(val) != 'string' || val == '')
		return;
	if (!(val in arr))
		push(arr, val);
}

function is_ipv4_literal(host) {
	if (type(host) != 'string')
		return false;
	let m = match(host, /^([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)$/);
	if (!m)
		return false;
	for (let i = 1; i <= 4; i++) {
		let v = int(m[i]);
		if (v < 0 || v > 255)
			return false;
	}
	return true;
}

function is_ipv6_literal(host) {
	if (type(host) != 'string' || index(host, ':') < 0)
		return false;
	return match(host, /^[0-9A-Fa-f:.]+$/) != null;
}

function is_ip_literal(host) {
	return is_ipv4_literal(host) || is_ipv6_literal(host);
}

function strip_brackets(host) {
	let h = trim_str(host);
	if (length(h) >= 2 && substr(h, 0, 1) == '[' && substr(h, length(h) - 1, 1) == ']')
		return substr(h, 1, length(h) - 2);
	return h;
}

function is_valid_host(host) {
	if (type(host) != 'string' || host == '')
		return false;
	for (let i = 0; i < length(host); i++) {
		let b = ord(host, i);
		if (b <= 32 || b == 127 || b == 44 || b == 47 || b == 63 ||
		    b == 35 || b == 64 || b == 91 || b == 93 || b == 92)
			return false;
	}
	return true;
}

function pct_encode(s) {
	if (type(s) != 'string')
		return '';
	let out = '';
	for (let i = 0; i < length(s); i++) {
		let b = ord(s, i);
		if ((b >= 48 && b <= 57) ||
		    (b >= 65 && b <= 90) ||
		    (b >= 97 && b <= 122) ||
		    b == 45 || b == 46 || b == 95 || b == 126) {
			out += substr(s, i, 1);
		} else {
			out += sprintf('%%%02X', b);
		}
	}
	return out;
}

function format_url_host(host) {
	if (is_ipv6_literal(host))
		return '[' + host + ']';
	return host;
}

function strip_crlf(s) {
	if (type(s) != 'string')
		return '';
	return replace(s, /[\r\n]+/g, '');
}

function normalize_extra_headers(hdrs) {
	if (type(hdrs) != 'object')
		return '';
	let klist = keys(hdrs);
	sort(klist);
	let lines = [];
	for (let k in klist) {
		let ck = trim_str(strip_crlf(k));
		if (ck == '')
			continue;
		let v = hdrs[k];
		if (type(v) == 'string') {
			push(lines, ck + ': ' + strip_crlf(v));
		} else if (type(v) == 'array') {
			for (let item in v) {
				if (type(item) == 'string')
					push(lines, ck + ': ' + strip_crlf(item));
			}
		}
	}
	return join('\r\n', lines);
}

function write_atomic(path, content, pid) {
	let tmp = path + '.tmp.' + pid;
	if (!fs.writefile(tmp, content) || !fs.rename(tmp, path)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function clean_bridge_dir(dir, keep_names) {
	if (dir == '')
		return;
	let entries = fs.lsdir(dir);
	if (type(entries) != 'array')
		return;
	for (let name in entries) {
		if (!match(name, /\.json$/))
			continue;
		if (keep_names != null && exists(keep_names, name))
			continue;
		fs.unlink(dir + '/' + name);
	}
}

let src_path = getenv('PRISM_SRC_PROFILE') || '';
let dst_path = getenv('PRISM_BRIDGE_DST_PROFILE') || '';
let bridge_dir = trim_str(getenv('PRISM_NAIVE_BRIDGE_DIR') || '');
let hosts_out = trim_str(getenv('PRISM_NAIVE_HOSTS_OUT') || '');
let naive_avail = (getenv('PRISM_NAIVE_AVAILABLE') || '0') == '1';
let pid = getenv('PRISM_PID') || '0';

let port_base = int(getenv('PRISM_NAIVE_PORT_BASE') || '10810');
if (port_base < 1024 || port_base > (65535 - MAX_PORTS))
	port_base = 10810;

if (src_path == '' || dst_path == '')
	exit(0);

let raw_text = fs.readfile(src_path);
if (raw_text == null || trim_str(raw_text) == '')
	exit(0);
if (substr(raw_text, 0, 3) == '\xef\xbb\xbf')
	raw_text = substr(raw_text, 3);

let src = null;
try {
	src = json(raw_text);
} catch (e) {
	exit(0);
}

if (type(src) != 'object' || type(src.outbounds) != 'array')
	exit(0);

let has_naive = false;
for (let ob in src.outbounds) {
	if (type(ob) == 'object' && type(ob.type) == 'string' && lc(ob.type) == 'naive') {
		has_naive = true;
		break;
	}
}

if (!has_naive) {
	clean_bridge_dir(bridge_dir, null);
	exit(0);
}

let new_outbounds = [];
let removed_tags = {};
let direct_hosts = [];
let groups = [];
let next_port = port_base;
let max_port_end = port_base + MAX_PORTS;

function find_or_create_group(concurrency, extra_headers, map_key, map_target) {
	for (let g in groups) {
		if (g.concurrency != concurrency || g.extra_headers != extra_headers)
			continue;
		if (map_key != '') {
			let mk_lc = lc(map_key);
			if (exists(g.map_dict, mk_lc) && lc(g.map_dict[mk_lc]) != lc(map_target))
				continue;
		}
		return g;
	}
	if (length(groups) >= MAX_GROUPS)
		return null;
	let g = {
		concurrency: concurrency,
		extra_headers: extra_headers,
		listens: [],
		proxies: [],
		map_dict: {},
		resolver_rules: []
	};
	push(groups, g);
	return g;
}

for (let i = 0; i < length(src.outbounds); i++) {
	let ob = src.outbounds[i];
	if (type(ob) != 'object' || type(ob.type) != 'string' || lc(ob.type) != 'naive') {
		push(new_outbounds, ob);
		continue;
	}

	let tag = (type(ob.tag) == 'string' && ob.tag != '') ? ob.tag : 'naive';
	let reason = '';

	let server = strip_brackets(ob.server);
	let server_port = ob.server_port;
	let tls_obj = (type(ob.tls) == 'object') ? ob.tls : null;
	let detour = (type(ob.detour) == 'string') ? trim_str(ob.detour) : '';

	if (!naive_avail) {
		reason = '/usr/bin/naive is missing or not executable';
	} else if (!is_valid_host(server)) {
		reason = 'invalid server address';
	} else if (type(server_port) != 'int' || server_port < 1 || server_port > 65535) {
		reason = 'invalid server_port';
	} else if (tls_obj != null && tls_obj.enabled === false) {
		reason = 'tls.enabled is false';
	} else if (detour != '' && lc(detour) != 'direct') {
		reason = 'unsupported non-direct detour';
	} else if (next_port >= max_port_end) {
		reason = 'exceeded maximum bridged naive outbounds';
	}

	if (reason != '') {
		warn(`naive-bridge: skipping naive outbound '${tag}' (${reason})\n`);
		removed_tags[tag] = true;
		continue;
	}

	let sni = (tls_obj != null && type(tls_obj.server_name) == 'string') ? strip_brackets(tls_obj.server_name) : '';
	let url_host = server;
	let map_key = '';
	let map_target = '';
	if (sni != '' && is_valid_host(sni) && lc(sni) != lc(server)) {
		url_host = sni;
		map_key = sni;
		map_target = server;
	}

	let concurrency = (type(ob.insecure_concurrency) == 'int' && ob.insecure_concurrency > 1) ? ob.insecure_concurrency : 1;
	let extra_headers = normalize_extra_headers(ob.extra_headers);

	let grp = find_or_create_group(concurrency, extra_headers, map_key, map_target);
	if (grp == null) {
		warn(`naive-bridge: skipping naive outbound '${tag}' (exceeded maximum naive groups)\n`);
		removed_tags[tag] = true;
		continue;
	}

	let scheme = (ob.quic === true) ? 'quic' : 'https';
	let user = (type(ob.username) == 'string') ? ob.username : '';
	let pass = (type(ob.password) == 'string') ? ob.password : '';
	let auth = '';
	if (user != '' || pass != '')
		auth = pct_encode(user) + ':' + pct_encode(pass) + '@';

	let proxy_url = scheme + '://' + auth + format_url_host(url_host) + ':' + server_port;
	let listen_port = next_port++;
	let listen_url = 'socks://127.0.0.1:' + listen_port;

	push(grp.listens, listen_url);
	push(grp.proxies, proxy_url);
	if (map_key != '') {
		let mk_lc = lc(map_key);
		if (!exists(grp.map_dict, mk_lc)) {
			grp.map_dict[mk_lc] = map_target;
			push(grp.resolver_rules, 'MAP ' + map_key + ' ' + map_target);
		}
	}

	if (!is_ip_literal(server))
		add_unique_str(direct_hosts, server);
	if (sni != '' && !is_ip_literal(sni))
		add_unique_str(direct_hosts, sni);

	push(new_outbounds, {
		type: 'socks',
		tag: tag,
		server: '127.0.0.1',
		server_port: listen_port,
		version: '5',
		network: 'tcp'
	});
}

if (length(keys(removed_tags)) > 0) {
	let fallback_direct = null;
	for (let ob in new_outbounds) {
		if (type(ob) == 'object' && type(ob.type) == 'string' && lc(ob.type) == 'direct' && type(ob.tag) == 'string' && ob.tag != '') {
			fallback_direct = ob.tag;
			break;
		}
	}

	for (let ob in new_outbounds) {
		if (type(ob) != 'object' || type(ob.type) != 'string')
			continue;
		let otype = lc(ob.type);
		if ((otype == 'selector' || otype == 'urltest') && type(ob.outbounds) == 'array') {
			let kept = [];
			for (let m in ob.outbounds) {
				if (type(m) == 'string' && !exists(removed_tags, m))
					push(kept, m);
			}
			if (length(kept) == 0 && fallback_direct != null)
				push(kept, fallback_direct);
			ob.outbounds = kept;
			if (type(ob['default']) == 'string' && exists(removed_tags, ob['default']))
				delete ob['default'];
		}
		if (type(ob.detour) == 'string' && exists(removed_tags, ob.detour))
			delete ob.detour;
	}

	if (type(src.endpoints) == 'array') {
		for (let ep in src.endpoints) {
			if (type(ep) == 'object' && type(ep.detour) == 'string' && exists(removed_tags, ep.detour))
				delete ep.detour;
		}
	}
	if (type(src.dns) == 'object' && type(src.dns.servers) == 'array') {
		for (let ds in src.dns.servers) {
			if (type(ds) == 'object' && type(ds.detour) == 'string' && exists(removed_tags, ds.detour))
				delete ds.detour;
		}
	}
	if (type(src.http_clients) == 'array') {
		for (let hc in src.http_clients) {
			if (type(hc) == 'object' && type(hc.detour) == 'string' && exists(removed_tags, hc.detour))
				delete hc.detour;
		}
	}
	if (type(src.route) == 'object') {
		if (type(src.route.rules) == 'array') {
			let kept_rules = [];
			for (let r in src.route.rules) {
				if (type(r) == 'object' && type(r.outbound) == 'string' && exists(removed_tags, r.outbound))
					continue;
				push(kept_rules, r);
			}
			src.route.rules = kept_rules;
		}
		if (type(src.route.final) == 'string' && exists(removed_tags, src.route.final))
			delete src.route.final;
	}
}

src.outbounds = new_outbounds;

if (!write_atomic(dst_path, sprintf('%.2J\n', src), pid)) {
	warn(`naive-bridge: failed to write bridged profile '${dst_path}'\n`);
	exit(1);
}

if (hosts_out != '' && length(direct_hosts) > 0) {
	if (!write_atomic(hosts_out, join('\n', direct_hosts) + '\n', pid)) {
		warn(`naive-bridge: failed to write direct hosts file '${hosts_out}'\n`);
		exit(1);
	}
}

if (bridge_dir != '') {
	let st = fs.stat(bridge_dir);
	if (st == null) {
		if (!fs.mkdir(bridge_dir, 0700)) {
			warn(`naive-bridge: failed to create bridge directory '${bridge_dir}'\n`);
			exit(1);
		}
	}
	let written = {};
	for (let gi = 0; gi < length(groups); gi++) {
		let g = groups[gi];
		let cfg = {
			listen: (length(g.listens) == 1) ? g.listens[0] : g.listens,
			proxy: (length(g.proxies) == 1) ? g.proxies[0] : g.proxies
		};
		if (g.concurrency > 1)
			cfg['insecure-concurrency'] = g.concurrency;
		if (g.extra_headers != '')
			cfg['extra-headers'] = g.extra_headers;
		if (length(g.resolver_rules) > 0)
			cfg['host-resolver-rules'] = join(', ', g.resolver_rules);

		let fname = gi + '.json';
		let fpath = bridge_dir + '/' + fname;
		if (!write_atomic(fpath, sprintf('%.2J\n', cfg), pid)) {
			warn(`naive-bridge: failed to write bridge config '${fpath}'\n`);
			exit(1);
		}
		written[fname] = true;
	}
	clean_bridge_dir(bridge_dir, written);
}

exit(0);
