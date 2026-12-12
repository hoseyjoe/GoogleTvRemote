package tv;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import sys.FileSystem;
import sys.io.File;

typedef RsaPublicKey = {
	modulus:Bytes, // big-endian magnitude, leading 0x00 bytes stripped
	exponent:Bytes // e.g. 0x010001 for 65537
}

/**
 * Manages the TLS certificates the protocol needs:
 *  - a persistent self-signed client certificate (this IS the remote's
 *    identity; the TV remembers it after pairing - don't delete certs/)
 *  - a copy of the TV's certificate (needed to compute the pairing secret)
 *
 * Both are made in-process where the ssl library can do it (see NativeCrypto,
 * which is the only way that works on Android), falling back to the `openssl`
 * CLI where it cannot. A tiny built-in ASN.1/DER walker extracts the RSA
 * public key parts.
 */
class CertStore {
	public var dir(default, null):String;

	public var clientCertPath(get, never):String;
	public var clientKeyPath(get, never):String;
	public var serverCertPath(get, never):String;

	inline function get_clientCertPath():String return dir + "/client-cert.pem";
	inline function get_clientKeyPath():String return dir + "/client-key.pem";
	inline function get_serverCertPath():String return dir + "/server-cert.pem";

	public function new(?dir:String) {
		var requested = (dir == null || StringTools.trim(dir) == "") ? "certs" : dir;
		this.dir = resolveWritableDir(requested);
	}

	static function resolveWritableDir(requested:String):String {
		var candidates:Array<String> = [requested];

		// Was `#if android`, which never compiled in (see isAndroid) — so on a
		// phone the only candidate was a relative "certs" beside a working
		// directory that is not writable, and the constructor threw.
		if (isAndroid()) {
			var home = Sys.getEnv("HOME");
			if (home != null && home != "") candidates.push(home + "/certs");
		}

		for (c in candidates) {
			if (ensureDirectory(c)) {
				return c;
			}
		}

		throw "Failed to create a writable certificate directory. Tried: " + candidates.join(", ");
	}

	static function ensureDirectory(path:String):Bool {
		try {
			if (!FileSystem.exists(path)) {
				FileSystem.createDirectory(path);
			}
			return FileSystem.exists(path) && FileSystem.isDirectory(path);
		} catch (_:Dynamic) {
			return false;
		}
	}

	// ---- locating the openssl binary --------------------------------------

	static var opensslExe:String = null;

	/** What the UI shows if the certificate work reaches this fallback on
	    Android, which it should not: NativeCrypto does it in-process there.
	    Seeing this means the app was built against an ssl library without
	    those primitives, because Android has no shell to run openssl in. */
	public static inline var NO_OPENSSL_ANDROID =
		"Pairing needs a client certificate, and this build cannot make one on "
		+ "Android: its ssl library has no key generation, and there is no "
		+ "OpenSSL command line to fall back to.";

	/** Runtime, not `#if android` — heaps-android deliberately does NOT define
	    that flag (it collides with haxeui-core's native-widget path), so the
	    conditional block further up this file never compiled in. */
	public static inline function isAndroid():Bool {
		return Sys.systemName() == "Android";
	}

	/**
	 * Find a usable openssl executable, in this order:
	 *  1. $OPENSSL_PATH (explicit override)
	 *  2. a copy bundled with the app in tools/ (next to the executable,
	 *     or under the working directory)
	 *  3. the PATH
	 *  4. the usual Windows install locations (including the copy that
	 *     ships with Git for Windows)
	 */
	public static function openssl():String {
		if (opensslExe != null) return opensslExe;
		// Android has no openssl binary and no way to be given one — but the
		// reason to check BEFORE looking is that asking is not free here.
		// sys.io.Process on this runtime does not fail on Android, it WEDGES:
		// the child never execs, the readAll() below never returns, and the
		// stall takes the whole app with it (a garbage collection cannot stop
		// a thread parked in a syscall, so every other thread waits on it too
		// — including the one drawing the UI). The app freezes with no error
		// and no crash, which is exactly what it looks like from the outside:
		// nothing responds. Never spawn anything here.
		if (isAndroid()) throw NO_OPENSSL_ANDROID;
		var exeName = Sys.systemName() == "Windows" ? "openssl.exe" : "openssl";
		var candidates:Array<String> = [];
		var env = Sys.getEnv("OPENSSL_PATH");
		if (env != null && env != "") candidates.push(env);
		// bundled copy: tools/ next to the program, and tools/ under the cwd
		var progDir = try haxe.io.Path.directory(Sys.programPath()) catch (_:Dynamic) null;
		if (progDir != null && progDir != "") candidates.push(progDir + "/tools/" + exeName);
		candidates.push("tools/" + exeName);
		candidates.push("openssl");
		if (Sys.systemName() == "Windows") {
			candidates = candidates.concat([
				"C:\\Program Files\\Git\\usr\\bin\\openssl.exe",
				"C:\\Program Files\\Git\\mingw64\\bin\\openssl.exe",
				"C:\\Program Files (x86)\\Git\\usr\\bin\\openssl.exe",
				"C:\\Program Files\\OpenSSL-Win64\\bin\\openssl.exe",
				"C:\\Program Files (x86)\\OpenSSL-Win32\\bin\\openssl.exe",
				"C:\\Program Files\\OpenSSL\\bin\\openssl.exe"
			]);
		}
		for (c in candidates) {
			if (opensslWorks(c)) {
				opensslExe = c;
				return c;
			}
		}
		throw "Could not find OpenSSL. Install it (Windows: winget install ShiningLight.OpenSSL.Light) "
			+ "or set the OPENSSL_PATH environment variable to the full path of openssl.exe, then restart the app.";
	}

	static function opensslWorks(cmd:String):Bool {
		return try {
			var p = new sys.io.Process(cmd, ["version"]);
			p.stdout.readAll();
			var code = p.exitCode();
			p.close();
			code == 0;
		} catch (_:Dynamic) false;
	}

	// ---- certificate operations --------------------------------------------

	/**
	 * The common name every install used to share. The TV files paired remotes
	 * by certificate subject, not by key: a second phone pairing under the same
	 * name REPLACED the first phone's entry, so only the last one to pair could
	 * connect. Google's own remote puts a per-device id in the name for the
	 * same reason. Kept only to recognise old certificates.
	 */
	static inline var LEGACY_CN = "HaxeUI-GoogleTV-Remote";

	/** Generate the client key/cert once; reused forever after. */
	public function ensureClientCert():Void {
		if (FileSystem.exists(clientCertPath) && FileSystem.exists(clientKeyPath)) return;
		// "-", not "/": openssl's -subj splits fields on "/".
		var cn = LEGACY_CN + "-" + newInstallId();
		// In-process first — it is the only way that works on Android, and it
		// is one less thing to have installed everywhere else. Falls through to
		// openssl on an ssl library too old to have the primitives.
		if (NativeCrypto.available()) {
			var made = NativeCrypto.makeSelfSigned(cn, 3650);
			if (made != null) {
				File.saveContent(clientKeyPath, made.key);
				File.saveContent(clientCertPath, made.cert);
				return;
			}
			throw "Could not generate a client certificate.";
		}
		var exe = openssl();
		var code = try Sys.command(exe, [
			"req", "-x509", "-newkey", "rsa:2048",
			"-keyout", clientKeyPath,
			"-out", clientCertPath,
			"-days", "3650", "-nodes",
			"-subj", "/CN=" + cn
		]) catch (e:Dynamic) -1;
		if (code != 0 || !FileSystem.exists(clientCertPath) || !FileSystem.exists(clientKeyPath))
			throw "OpenSSL failed to generate a client certificate (using: " + exe + ")";
	}

	/**
	 * ensureClientCert, for pairing: a certificate still under the shared
	 * LEGACY_CN is thrown away first and a uniquely named one made instead.
	 *
	 * Only here, not on every connect. Pairing is the one moment a new
	 * identity costs nothing (the user is entering a code anyway), whereas
	 * swapping it on connect would un-pair a phone that works today.
	 */
	public function ensurePairableClientCert():Void {
		if (FileSystem.exists(clientCertPath) && hasLegacyName(clientCertPath)) {
			try FileSystem.deleteFile(clientCertPath) catch (_:Dynamic) {}
			try FileSystem.deleteFile(clientKeyPath) catch (_:Dynamic) {}
		}
		ensureClientCert();
	}

	/**
	 * Is this certificate named exactly LEGACY_CN? Looks for the name as a
	 * complete DER string (UTF8String 0x0C or PrintableString 0x13, then its
	 * length, then the bytes). The length byte is what tells the old name
	 * apart from a new one, which starts with the same characters.
	 */
	static function hasLegacyName(path:String):Bool {
		var der = try pemToDer(File.getContent(path)) catch (_:Dynamic) return false;
		var name = Bytes.ofString(LEGACY_CN);
		var i = 0;
		while (i + 2 + name.length <= der.length) {
			var tag = der.get(i);
			if ((tag == 0x0C || tag == 0x13) && der.get(i + 1) == name.length
				&& der.sub(i + 2, name.length).compare(name) == 0)
				return true;
			i++;
		}
		return false;
	}

	/** 16 hex characters. Names this install to the TV; not a secret. */
	static function newInstallId():String {
		var s = new StringBuf();
		s.add(StringTools.hex(Std.int(Sys.time()) & 0xFFFFFFF, 8)); // install time
		for (_ in 0...2) s.add(StringTools.hex(Std.random(0x10000), 4));
		return s.toString().toLowerCase();
	}

	/**
	 * Cache the TV's certificate — the pairing secret is a hash over its
	 * public key, so we need the bytes it actually presented.
	 *
	 * Preferred way is to open the TLS connection ourselves and read the peer
	 * certificate off it; `openssl s_client` was only ever doing the same
	 * handshake in another process. Falls back to that where the ssl library
	 * cannot hand the certificate back (and on Android there is no fallback,
	 * which is fine — there the first path is the one that works).
	 */
	public function fetchServerCert(host:String, port:Int):Void {
		if (NativeCrypto.available() && fetchServerCertNative(host, port)) return;
		var p = new sys.io.Process(openssl(), ["s_client", "-connect", host + ":" + port]);
		try p.stdin.close() catch (_:Dynamic) {}
		var out = try p.stdout.readAll().toString() catch (_:Dynamic) "";
		try p.close() catch (_:Dynamic) {}

		var begin = "-----BEGIN CERTIFICATE-----";
		var endMarker = "-----END CERTIFICATE-----";
		var start = out.indexOf(begin);
		var end = out.indexOf(endMarker);
		if (start < 0 || end < 0)
			throw "Could not retrieve the TV's certificate from " + host + ":" + port + ". Is the TV on and on the same network?";
		File.saveContent(serverCertPath, out.substring(start, end + endMarker.length) + "\n");
	}

	/**
	 * Handshake with the TV and keep what it presented, as PEM (which is what
	 * publicKeyFromPem reads back). The certificate is self-signed and is the
	 * thing being identified, so there is nothing to verify it against —
	 * verification off is the protocol, not a shortcut.
	 */
	function fetchServerCertNative(host:String, port:Int):Bool {
		var sock:sys.ssl.Socket = null;
		return try {
			sock = new sys.ssl.Socket();
			sock.verifyCert = false;
			// Present the client certificate, exactly as PairingSession does.
			// The TV asks for one during the handshake, and a handshake that
			// offers none does not get far enough to have a peer certificate
			// to read — which is the whole reason we are here.
			if (FileSystem.exists(clientCertPath) && FileSystem.exists(clientKeyPath))
				sock.setCertificate(
					sys.ssl.Certificate.loadFile(clientCertPath),
					sys.ssl.Key.loadFile(clientKeyPath)
				);
			sock.connect(new sys.net.Host(host), port);
			var der = NativeCrypto.peerCertificateDer(sock);
			sock.close();
			sock = null;
			if (der == null) return false;
			File.saveContent(serverCertPath, derToPem(der));
			true;
		} catch (_:Dynamic) {
			if (sock != null) try sock.close() catch (_:Dynamic) {}
			false;
		}
	}

	/** DER to a PEM certificate block, 64 base64 characters to the line. */
	static function derToPem(der:Bytes):String {
		var b64 = Base64.encode(der);
		var out = new StringBuf();
		out.add("-----BEGIN CERTIFICATE-----\n");
		var i = 0;
		while (i < b64.length) {
			var n = (i + 64 <= b64.length) ? 64 : b64.length - i;
			out.add(b64.substr(i, n));
			out.add("\n");
			i += n;
		}
		out.add("-----END CERTIFICATE-----\n");
		return out.toString();
	}

	/** Extract the RSA public key (modulus + exponent) from a PEM certificate. */
	public function publicKeyFromPem(path:String):RsaPublicKey {
		var der = pemToDer(File.getContent(path));
		var key = Asn1.findRsaPublicKey(der);
		if (key == null) throw "Could not extract an RSA public key from " + path;
		return key;
	}

	static function pemToDer(pem:String):Bytes {
		var begin = "-----BEGIN CERTIFICATE-----";
		var endMarker = "-----END CERTIFICATE-----";
		var start = pem.indexOf(begin);
		var end = pem.indexOf(endMarker);
		if (start < 0 || end < 0) throw "Not a PEM certificate";
		var b64 = pem.substring(start + begin.length, end);
		b64 = ~/[^A-Za-z0-9+\/=]/g.replace(b64, "");
		return Base64.decode(b64);
	}
}

/**
 * Just enough DER parsing to locate an RSA public key inside an X.509
 * certificate: scan for a BIT STRING whose content (after the pad byte) is
 * exactly SEQUENCE { INTEGER modulus, INTEGER exponent }.
 */
class Asn1 {
	public static function findRsaPublicKey(der:Bytes):Null<RsaPublicKey> {
		return scan(der, 0, der.length);
	}

	static function scan(b:Bytes, pos:Int, end:Int):Null<RsaPublicKey> {
		while (pos < end) {
			var tlv = readTlv(b, pos, end);
			if (tlv == null) return null;
			// BIT STRING: first content byte is the unused-bits count
			if (tlv.tag == 0x03 && tlv.len > 1) {
				var key = tryRsa(b, tlv.contentPos + 1, tlv.contentPos + tlv.len);
				if (key != null) return key;
			}
			// recurse into constructed types (SEQUENCE, SET, context tags)
			if ((tlv.tag & 0x20) != 0) {
				var key = scan(b, tlv.contentPos, tlv.contentPos + tlv.len);
				if (key != null) return key;
			}
			pos = tlv.contentPos + tlv.len;
		}
		return null;
	}

	static function tryRsa(b:Bytes, pos:Int, end:Int):Null<RsaPublicKey> {
		var seq = readTlv(b, pos, end);
		if (seq == null || seq.tag != 0x30) return null;
		if (seq.contentPos + seq.len != end) return null; // must fill the bit string exactly
		var m = readTlv(b, seq.contentPos, end);
		if (m == null || m.tag != 0x02) return null;
		var e = readTlv(b, m.contentPos + m.len, end);
		if (e == null || e.tag != 0x02) return null;
		if (e.contentPos + e.len != end) return null;
		return {
			modulus: stripLeadingZeros(b.sub(m.contentPos, m.len)),
			exponent: stripLeadingZeros(b.sub(e.contentPos, e.len))
		};
	}

	/**
	 * DER INTEGERs carry a leading 0x00 when the high bit is set, but the
	 * pairing hash uses the bare big-endian magnitude (this matches the
	 * androidtvremote2 and androidtv-remote reference implementations).
	 * Note: 65537 stays 0x010001 - only 0x00 bytes are stripped.
	 */
	static function stripLeadingZeros(b:Bytes):Bytes {
		var i = 0;
		while (i < b.length - 1 && b.get(i) == 0) i++;
		return i == 0 ? b : b.sub(i, b.length - i);
	}

	static function readTlv(b:Bytes, pos:Int, end:Int):Null<{tag:Int, len:Int, contentPos:Int}> {
		if (pos + 2 > end) return null;
		var tag = b.get(pos);
		if ((tag & 0x1F) == 0x1F) return null; // multi-byte tags: not needed for X.509
		var p = pos + 1;
		var lenByte = b.get(p++);
		var len = 0;
		if ((lenByte & 0x80) == 0) {
			len = lenByte;
		} else {
			var n = lenByte & 0x7F;
			if (n == 0 || n > 4 || p + n > end) return null;
			for (_ in 0...n) len = (len << 8) | b.get(p++);
		}
		if (p + len > end) return null;
		return {tag: tag, len: len, contentPos: p};
	}
}
