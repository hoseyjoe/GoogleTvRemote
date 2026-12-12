package tv;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import sys.net.Host;
import sys.net.Socket;
import sys.thread.Deque;
import sys.thread.Mutex;
import sys.thread.Thread;

/**
 * Discovery of Google TV / Android TV devices, using three strategies:
 *
 *  1. mDNS multicast query for "_androidtvremote2._tcp.local" with the QU
 *     bit set (Haxe's std lib can't join a multicast group, so we ask for
 *     unicast replies instead).
 *  2. The same query sent as unicast directly to every address of each
 *     local /24 subnet. Stateful firewalls (notably Windows') often drop
 *     replies to the multicast query because they arrive from the TV's own
 *     IP and match no outbound flow; unicast replies don't have that
 *     problem, and this also survives VPNs hijacking the multicast route.
 *  3. TLS probes of port 6466 (the remote-control port itself): previously
 *     known IPs are probed immediately. Android probes the local subnet
 *     directly because apps cannot read its neighbor table; desktop systems
	 *     probe the devices the UDP sweep pulled into their ARP cache midway
	 *     through the scan. This finds TVs whose mDNS responder stays silent.
	 *     TLS is preferred; Android falls back to a fresh TCP connection to the
	 *     protocol-specific port because its HashLink TLS probe can reject a
	 *     service that the normal remote session connects to successfully.
 */
class Discovery {
	public static inline var SERVICE = "_androidtvremote2._tcp.local";

	static inline var REMOTE_PORT = 6466; // = RemoteSession.PORT
	static var tlsMutex = new Mutex();

	/**
	 * Blocking scan - run on a background thread. Calls onFound(name, ip)
	 * once per TV discovered (deduplicated by IP, possibly from probe
	 * worker threads - make the callback thread-safe, e.g. EventBus.push).
	 * hintIps: previously known TV addresses to check first (may be null).
	 * certs: used for the TLS handshake in probes (client certificate).
	 */
	public static function scan(timeoutSec:Float, hintIps:Array<String>, certs:CertStore, onFound:(name:String, ip:String) -> Void):Void {
		Platform.withMulticast(() -> scanWithin(timeoutSec, hintIps, certs, onFound));
	}

	static function scanWithin(timeoutSec:Float, hintIps:Array<String>, certs:CertStore, onFound:(name:String, ip:String) -> Void):Void {
		// probes need the client certificate for a full handshake; without
		// one (e.g. openssl missing) we simply skip the probe strategy
		var probeCerts:CertStore = try {
			certs.ensureClientCert();
			certs;
		} catch (_:Dynamic) null;

		var sock = new Udp();
		sock.setTimeout(0.5);

		var seen = new Map<String, Bool>();
		var seenMutex = new Mutex();
		function report(name:String, ip:String):Void {
			seenMutex.acquire();
			var isNew = !seen.exists(ip);
			if (isNew) seen.set(ip, true);
			seenMutex.release();
			if (isNew) onFound(name, ip);
		}

		var query = buildQuery();
		var subnets = collectSubnets(hintIps);
		sendQueries(sock, query, subnets);

		var deadline = Sys.time() + timeoutSec;

		// TVs we knew about get a direct TLS knock right away
		if (hintIps != null && hintIps.length > 0)
			tlsProbe(hintIps.copy(), probeCerts, report, deadline);
		// Android apps cannot read the ARP table, so probe the candidate subnet
		// directly. Short LAN timeouts and a wider pool keep this inside the scan.
		if (Platform.isAndroid())
			subnetTlsProbe(subnetHosts(subnets), probeCerts, report, deadline);

		var buf = Bytes.alloc(4096);
		var midway = false;

		while (Sys.time() < deadline) {
			var got = sock.receive(buf);
			if (got.len > 0) {
				var name = parseResponse(buf.sub(0, got.len));
				if (name != null) report(name, got.ip);
			} else if (!midway && Sys.time() > deadline - timeoutSec / 2) {
				midway = true;
				// second round of queries, plus TLS probes of everything the
				// UDP sweep has meanwhile pulled into the ARP cache
				sendQueries(sock, query, subnets);
				tlsProbe(arpHosts(), probeCerts, report, deadline);
			}
		}
		sock.close();
	}

	// ---- strategy 1+2: mDNS ---------------------------------------------------

	/** Multicast query plus a unicast sweep of each subnet prefix. */
	static function sendQueries(sock:Udp, query:Bytes, prefixes:Array<String>):Void {
		sock.sendTo(query, "224.0.0.251", 5353);
		for (prefix in prefixes)
			for (i in 1...255)
				sock.sendTo(query, prefix + i, 5353);
	}

	/** /24 prefixes ("a.b.c.") of all local addresses plus any hint IPs. */
	static function collectSubnets(hintIps:Array<String>):Array<String> {
		var prefixes:Array<String> = [];
		var all = localIPv4s();
		if (hintIps != null) all = all.concat(hintIps);
		for (ip in all) {
			var p = ip.split(".");
			if (p.length != 4) continue;
			var prefix = p[0] + "." + p[1] + "." + p[2] + ".";
			if (prefixes.indexOf(prefix) < 0) prefixes.push(prefix);
		}
		return prefixes;
	}

	static function subnetHosts(prefixes:Array<String>):Array<String> {
		var hosts:Array<String> = [];
		for (prefix in prefixes)
			for (i in 1...255)
				hosts.push(prefix + i);
		return hosts;
	}

	/** All private IPv4 addresses of this machine (parsed from OS tools). */
	static function localIPv4s():Array<String> {
		var ips:Array<String> = [];
		var commands = Sys.systemName() == "Windows"
			? [{cmd: "ipconfig", args: ([] : Array<String>)}]
			: [{cmd: "ip", args: ["addr"]}, {cmd: "ifconfig", args: ([] : Array<String>)}];
		for (c in commands) {
			extractPrivateIps(runCommand(c.cmd, c.args), ips);
			if (ips.length > 0) break;
		}
		// Nothing from the OS tools — on Android there is nothing BY DESIGN,
		// they are never run there, so this is the only strategy that answers
		// and the whole unicast sweep depends on it.
		if (ips.length == 0)
			for (ip in localIpsViaSocket()) ips.push(ip);
		if (ips.length == 0) {
			// last resort: whatever the hostname resolves to
			try {
				var ip = new Host(Host.localhost()).toString();
				if (isPrivate(ip)) ips.push(ip);
			} catch (_:Dynamic) {}
		}
		return ips;
	}

	/**
	 * Every LAN address this device holds, found by asking the kernel where a
	 * packet to each candidate network would leave from.
	 *
	 * `connect()` on a datagram socket sends nothing. It performs the ROUTE
	 * LOOKUP and binds the local end to whichever interface won — so reading
	 * the socket's own address back names the interface attached to that
	 * network, and a candidate with no route simply fails and is skipped.
	 * Hundreds of these cost nothing: no packets, no permissions, no waiting.
	 *
	 * WHY IT ASKS ABOUT PARTICULAR NETWORKS RATHER THAN THE INTERNET. Asking
	 * where a packet to 8.8.8.8 would go is asking for the DEFAULT route, and
	 * on a phone that is mobile data even while Wi-Fi is up — on an IPv6-only
	 * carrier a 464XLAT stub holding 192.0.0.4, which is not a LAN address and
	 * finds no TV. The LAN is a route, not the default route. Reading
	 * /proc/net/route would say so directly and is how this was first written,
	 * but Android does not let an app read /proc/net at all (the shell can,
	 * which is a good way to convince yourself it works when it does not).
	 *
	 * All of them, not the first: a phone can hold a private address on the
	 * cellular side too, and sweeping one subnet more is 254 stray packets,
	 * while guessing wrong finds nothing at all.
	 */
	static function localIpsViaSocket():Array<String> {
		var found:Array<String> = [];
		inline function probe(dest:String) {
			if (found.length >= MAX_LOCAL_IPS) return;
			var ip = routeLookup(dest);
			if (ip != null && found.indexOf(ip) < 0) found.push(ip);
		}
		// The mDNS group first: it is precisely the network about to be asked.
		probe("224.0.0.251");
		for (i in 0...256) probe("192.168." + i + ".1");
		for (i in 16...32) probe("172." + i + ".0.1");
		for (i in 0...256) probe("10." + i + ".0.1");
		return found;
	}

	/** More than this many local networks is a machine we are not going to
	    sweep exhaustively anyway. */
	static inline var MAX_LOCAL_IPS = 4;

	/** Our own address on the route to `dest`, or null if there is no route
	    there or it does not leave from a private network. */
	static function routeLookup(dest:String):Null<String> {
		var ip = Udp.localAddressToward(dest);
		return (ip != null && isPrivate(ip)) ? ip : null;
	}

	// ---- strategy 3: TCP probing ----------------------------------------------

	/**
	 * Try a full TLS handshake against the remote-control port on each IP,
	 * from a small pool of worker threads. Only devices that complete the
	 * handshake are reported - that's what distinguishes a real Android TV
	 * remote service from a device that merely accepts TCP connections.
	 * With no client certificate available (certs == null), falls back to a
	 * plain TCP connect, which may report false positives.
	 */
	static function tlsProbe(ips:Array<String>, certs:CertStore, report:(name:String, ip:String) -> Void, deadline:Float,
		maxWorkers:Int = 8):Void {
		if (ips == null || ips.length == 0) return;
		var work = new Deque<String>();
		for (ip in ips) work.add(ip);
		var workers = ips.length < maxWorkers ? ips.length : maxWorkers;
		for (_ in 0...workers) {
			Thread.create(() -> {
				while (Sys.time() < deadline + 2) {
					var ip = work.pop(false);
					if (ip == null) break;
					if (tlsConnect(ip, certs, 2.0))
						report("Android TV", ip);
				}
			});
		}
	}

	/** Android cannot list neighbors. Start every connection nonblocking and
	    select them on this thread: worker threads parked in connect() prevent
	    HashLink from completing a GC pause. */
	static function subnetTlsProbe(ips:Array<String>, certs:CertStore,
		report:(name:String, ip:String) -> Void, deadline:Float):Void {
		#if jvm
		// No select() or non-blocking sockets in Haxe's JVM library — and no
		// need: JVM threads parked in connect() hold nothing up, so a pool of
		// them doing short blocking connects is the plain way.
		var work = new Deque<String>();
		for (ip in ips) work.add(ip);
		var open = new Deque<String>();
		var done = new Deque<Bool>();
		var workers = 32;
		for (_ in 0...workers) {
			Thread.create(() -> {
				while (Sys.time() < deadline) {
					var ip = work.pop(false);
					if (ip == null) break;
					var s = new java.net.Socket();
					try {
						s.connect(new java.net.InetSocketAddress(ip, REMOTE_PORT), 300);
						open.add(ip);
					} catch (_:Dynamic) {}
					try s.close() catch (_:Dynamic) {}
				}
				done.add(true);
			});
		}
		for (_ in 0...workers) done.pop(true);
		var openIps:Array<String> = [];
		while (true) {
			var ip = open.pop(false);
			if (ip == null) break;
			openIps.push(ip);
		}
		#else
		var pending:Array<Socket> = [];
		var pendingIps:Array<String> = [];
		for (ip in ips) {
			if (Sys.time() >= deadline) break;
			var socket = new Socket();
			try {
				socket.setBlocking(false);
				socket.connect(new Host(ip), REMOTE_PORT);
			} catch (_:Dynamic) {}
			pending.push(socket);
			pendingIps.push(ip);
		}

		var openIps:Array<String> = [];
		var selectDeadline = Sys.time() + Math.min(2.0, deadline - Sys.time());
		while (pending.length > 0 && Sys.time() < selectDeadline) {
			var selected = try Socket.select([], pending, pending, selectDeadline - Sys.time()) catch (_:Dynamic) null;
			if (selected == null) break;
			var ready = selected.write.concat(selected.others);
			if (ready.length == 0) break;
			for (socket in ready) {
				var index = pending.indexOf(socket);
				if (index < 0) continue;
				openIps.push(pendingIps[index]);
				pending.splice(index, 1);
				pendingIps.splice(index, 1);
				try socket.close() catch (_:Dynamic) {}
			}
		}
		for (socket in pending) try socket.close() catch (_:Dynamic) {}
		#end

		for (ip in openIps)
			if (Sys.time() < deadline + 2
				&& (tlsConnect(ip, certs, 2.0) || tlsConnect(ip, null, 2.0)))
				report("Android TV", ip);
	}

	/** HashLink's SSL default-certificate initialization is not thread-safe. */
	static function tlsConnect(ip:String, certs:CertStore, timeoutSec:Float):Bool {
		tlsMutex.acquire();
		var connected = try {
			if (certs != null) {
				TlsSocket.connect(ip, REMOTE_PORT, certs, timeoutSec).close();
			} else {
				var socket = new Socket();
				socket.setTimeout(timeoutSec);
				try socket.connect(new Host(ip), REMOTE_PORT) catch (e:Dynamic) {
					try socket.close() catch (_:Dynamic) {}
					throw e;
				}
				try socket.close() catch (_:Dynamic) {}
			}
			true;
		} catch (_:Dynamic) {
			false;
		}
		tlsMutex.release();
		return connected;
	}

	/** IPs currently in the OS ARP/neighbor cache. */
	static function arpHosts():Array<String> {
		var ips:Array<String> = [];
		for (c in [{cmd: "arp", args: ["-a"]}, {cmd: "ip", args: ["neigh"]}]) {
			var out = runCommand(c.cmd, c.args);
			if (out != "") {
				extractPrivateIps(out, ips);
				break;
			}
		}
		return ips;
	}

	// ---- helpers ---------------------------------------------------------------

	static function runCommand(cmd:String, args:Array<String>):String {
		// Never on Android: spawning a process there wedges the runtime and
		// freezes the whole app. CertStore.openssl has the full account.
		if (Platform.isAndroid()) return "";
		return try {
			var p = new sys.io.Process(cmd, args);
			var out = p.stdout.readAll().toString();
			p.close();
			out;
		} catch (_:Dynamic) "";
	}

	static function extractPrivateIps(text:String, into:Array<String>):Void {
		var re = ~/(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})/;
		var pos = 0;
		while (re.matchSub(text, pos)) {
			var ip = re.matched(1);
			var mp = re.matchedPos();
			pos = mp.pos + mp.len;
			if (isPrivate(ip) && !StringTools.endsWith(ip, ".255") && into.indexOf(ip) < 0)
				into.push(ip);
		}
	}

	static function isPrivate(ip:String):Bool {
		var p = ip.split(".");
		if (p.length != 4) return false;
		var a = Std.parseInt(p[0]);
		var b = Std.parseInt(p[1]);
		if (a == null || b == null) return false;
		if (a == 10) return true;
		if (a == 192 && b == 168) return true;
		if (a == 172 && b >= 16 && b <= 31) return true;
		return false;
	}

	/** One-question mDNS query: PTR for SERVICE, class IN with the QU bit. */
	static function buildQuery():Bytes {
		var out = new BytesBuffer();
		out.addByte(0); out.addByte(0); // transaction ID (0 for mDNS)
		out.addByte(0); out.addByte(0); // flags: standard query
		out.addByte(0); out.addByte(1); // QDCOUNT = 1
		for (_ in 0...3) { out.addByte(0); out.addByte(0); } // AN/NS/AR = 0
		for (label in SERVICE.split(".")) {
			out.addByte(label.length);
			for (i in 0...label.length) out.addByte(StringTools.fastCodeAt(label, i));
		}
		out.addByte(0); // root
		out.addByte(0); out.addByte(12);   // QTYPE  = PTR
		out.addByte(0x80); out.addByte(1); // QCLASS = IN + QU (unicast reply)
		return out.getBytes();
	}

	/**
	 * If the packet is a DNS response advertising SERVICE, return the TV's
	 * friendly instance name; otherwise null. The TV's IP is simply the
	 * packet's source address, so only the name is extracted here.
	 */
	static function parseResponse(b:Bytes):Null<String> {
		if (b.length < 12) return null;
		var flags = (b.get(2) << 8) | b.get(3);
		if ((flags & 0x8000) == 0) return null; // not a response
		var qd = (b.get(4) << 8) | b.get(5);
		var an = (b.get(6) << 8) | b.get(7);
		var ns = (b.get(8) << 8) | b.get(9);
		var ar = (b.get(10) << 8) | b.get(11);

		var pos = 12;
		for (_ in 0...qd) {
			var n = readName(b, pos);
			if (n == null) return null;
			pos = n.next + 4; // qtype + qclass
		}

		var sawService = false;
		var instance:String = null;
		for (_ in 0...(an + ns + ar)) {
			var n = readName(b, pos);
			if (n == null) break;
			pos = n.next;
			if (pos + 10 > b.length) break;
			var type = (b.get(pos) << 8) | b.get(pos + 1);
			var rdlen = (b.get(pos + 8) << 8) | b.get(pos + 9);
			var rdata = pos + 10;
			pos = rdata + rdlen;
			if (pos > b.length) break;

			// PTR for our service -> RDATA is "<Friendly Name>._androidtvremote2._tcp.local"
			if (type == 12 && StringTools.startsWith(n.name.toLowerCase(), "_androidtvremote2._tcp")) {
				sawService = true;
				var target = readName(b, rdata);
				if (target != null) {
					var cut = target.name.indexOf("._");
					instance = cut > 0 ? target.name.substr(0, cut) : target.name;
				}
			}
		}
		if (!sawService) return null;
		return (instance == null || instance == "") ? "Google TV" : instance;
	}

	/** Read a DNS name, following compression pointers (RFC 1035 4.1.4). */
	static function readName(b:Bytes, pos:Int):Null<{name:String, next:Int}> {
		var parts:Array<String> = [];
		var p = pos;
		var next = -1;
		var hops = 0;
		while (true) {
			if (p >= b.length || ++hops > 64) return null;
			var len = b.get(p);
			if (len == 0) {
				p++;
				break;
			}
			if ((len & 0xC0) == 0xC0) {
				if (p + 1 >= b.length) return null;
				var ptr = ((len & 0x3F) << 8) | b.get(p + 1);
				if (next < 0) next = p + 2;
				p = ptr;
				continue;
			}
			if (p + 1 + len > b.length) return null;
			parts.push(b.sub(p + 1, len).toString());
			p += 1 + len;
		}
		return {name: parts.join("."), next: next < 0 ? p : next};
	}
}
