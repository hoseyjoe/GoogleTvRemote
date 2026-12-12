package tv;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/**
 * Just enough DER WRITING to build an X.509 certificate by hand — the
 * reading half lives in CertStore's Asn1.
 *
 * Only the JVM needs it. HashLink makes its certificate in C (NativeCrypto),
 * but Android's Java has no public API for writing one: it can generate the
 * key and sign the bytes, so the bytes in between are ours to lay out. Plain
 * Haxe on purpose, so it runs (and is checked) on every target.
 */
class Der {
	public static function tlv(tag:Int, content:Bytes):Bytes {
		var out = new BytesBuffer();
		out.addByte(tag);
		var n = content.length;
		if (n < 0x80) {
			out.addByte(n);
		} else {
			var lenBytes:Array<Int> = [];
			while (n > 0) {
				lenBytes.unshift(n & 0xFF);
				n >>>= 8;
			}
			out.addByte(0x80 | lenBytes.length);
			for (b in lenBytes) out.addByte(b);
		}
		out.add(content);
		return out.getBytes();
	}

	public static function seq(parts:Array<Bytes>):Bytes return tlv(0x30, concat(parts));

	public static function set(parts:Array<Bytes>):Bytes return tlv(0x31, concat(parts));

	/** [n] EXPLICIT, as a certificate's version is wrapped. */
	public static function explicit(n:Int, content:Bytes):Bytes return tlv(0xA0 | n, content);

	public static function nul():Bytes return tlv(0x05, Bytes.alloc(0));

	public static function utf8(s:String):Bytes return tlv(0x0C, Bytes.ofString(s));

	/** A BIT STRING of whole bytes: the leading 0 says no bits are unused. */
	public static function bitString(b:Bytes):Bytes {
		var c = Bytes.alloc(b.length + 1);
		c.set(0, 0);
		c.blit(1, b, 0, b.length);
		return tlv(0x03, c);
	}

	/** A non-negative INTEGER from its big-endian magnitude. */
	public static function int(magnitude:Bytes):Bytes {
		var i = 0;
		while (i < magnitude.length - 1 && magnitude.get(i) == 0) i++;
		var m = magnitude.sub(i, magnitude.length - i);
		if (m.length == 0 || (m.get(0) & 0x80) != 0) {
			// a set high bit would read as negative: pad with a zero byte
			var padded = Bytes.alloc(m.length + 1);
			padded.set(0, 0);
			padded.blit(1, m, 0, m.length);
			m = padded;
		}
		return tlv(0x02, m);
	}

	public static function smallInt(v:Int):Bytes {
		var b = Bytes.alloc(4);
		b.set(0, (v >>> 24) & 0xFF);
		b.set(1, (v >>> 16) & 0xFF);
		b.set(2, (v >>> 8) & 0xFF);
		b.set(3, v & 0xFF);
		return int(b);
	}

	public static function oid(dotted:String):Bytes {
		var parts = [for (p in dotted.split(".")) Std.parseInt(p)];
		var out = new BytesBuffer();
		out.addByte(parts[0] * 40 + parts[1]);
		for (k in 2...parts.length) {
			var v = parts[k];
			var groups:Array<Int> = [v & 0x7F];
			v >>>= 7;
			while (v > 0) {
				groups.unshift((v & 0x7F) | 0x80);
				v >>>= 7;
			}
			for (g in groups) out.addByte(g);
		}
		return tlv(0x06, out.getBytes());
	}

	/** UTCTime, "YYMMDDHHMMSSZ". Good until 2049, which is when X.509 wants
	    GeneralizedTime instead; a ten-year certificate is nowhere near it. */
	public static function utcTime(epochSeconds:Float):Bytes {
		var d = Date.fromTime(epochSeconds * 1000);
		inline function two(n:Int) return (n < 10 ? "0" : "") + n;
		var s = two(d.getUTCFullYear() % 100) + two(d.getUTCMonth() + 1) + two(d.getUTCDate())
			+ two(d.getUTCHours()) + two(d.getUTCMinutes()) + two(d.getUTCSeconds()) + "Z";
		return tlv(0x17, Bytes.ofString(s));
	}

	/** DER as a PEM block, 64 base64 characters to the line. */
	public static function pem(label:String, der:Bytes):String {
		var b64 = Base64.encode(der);
		var out = new StringBuf();
		out.add("-----BEGIN " + label + "-----\n");
		var i = 0;
		while (i < b64.length) {
			var n = (i + 64 <= b64.length) ? 64 : b64.length - i;
			out.add(b64.substr(i, n));
			out.add("\n");
			i += n;
		}
		out.add("-----END " + label + "-----\n");
		return out.toString();
	}

	/** The DER inside the first PEM block labelled `label`; null if there is none. */
	public static function fromPem(text:String, label:String):Null<Bytes> {
		var begin = "-----BEGIN " + label + "-----";
		var end = "-----END " + label + "-----";
		var a = text.indexOf(begin);
		var b = text.indexOf(end);
		if (a < 0 || b < 0) return null;
		var b64 = ~/[^A-Za-z0-9+\/=]/g.replace(text.substring(a + begin.length, b), "");
		return Base64.decode(b64);
	}

	static function concat(parts:Array<Bytes>):Bytes {
		var out = new BytesBuffer();
		for (p in parts) out.add(p);
		return out.getBytes();
	}
}
