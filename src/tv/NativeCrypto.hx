package tv;

import haxe.io.Bytes;

/**
 * The certificate work done in-process, instead of by shelling out to openssl.
 *
 * WHY THIS EXISTS. The protocol needs a client certificate — a persistent RSA
 * identity the TV remembers after pairing — and a copy of the TV's own
 * certificate, whose public key goes into the pairing hash. CertStore made both
 * by running the `openssl` command line, which is fine on a desktop and
 * impossible on Android: there is no openssl binary there, and asking for one
 * does not merely fail, it wedges the whole app (see CertStore.openssl).
 *
 * WHAT IT BINDS. Four primitives added to HashLink's ssl library (libs/ssl/
 * ssl.c), which is mbedtls and could always do this — key generation, key
 * writing and certificate writing are all compiled in; nothing had exposed
 * them. The C has two implementations because mbedtls 4 moved key generation
 * to PSA; the Android build uses that one.
 *
 *   ssl_key_generate_rsa       an RSA private key
 *   ssl_key_write_pem          that key as PEM
 *   ssl_cert_write_self_signed a self-signed certificate over it, as PEM
 *   ssl_cert_get_der           any certificate's raw DER, which is what the
 *                              pairing hash is computed over
 *
 * OPTIONAL, AND THAT IS THE POINT. They are declared `?ssl`, so a HashLink
 * whose ssl library predates them still loads and runs — `available()` answers
 * false and CertStore falls back to openssl. That is what keeps the desktop
 * build working against a stock ssl.hdll while the phone uses the new path.
 */
#if hl
private typedef CertPtr = hl.Abstract<"hl_ssl_cert">;
private typedef KeyPtr = hl.Abstract<"hl_ssl_pkey">;
#end

class NativeCrypto {
	#if hl
	// The pointer types the ssl library actually passes around. Declared as
	// the same hl.Abstract the standard library uses for them — `Dynamic`
	// compiles and links and then hands C something that is not the pointer,
	// so every call answers null for no stated reason.
	@:hlNative("?ssl", "key_generate_rsa")
	static function _keyGenerateRsa(bits:Int):KeyPtr {
		return null;
	}

	@:hlNative("?ssl", "key_write_pem")
	static function _keyWritePem(key:KeyPtr):hl.Bytes {
		return null;
	}

	@:hlNative("?ssl", "cert_write_self_signed")
	static function _certWriteSelfSigned(key:KeyPtr, cn:hl.Bytes, days:Int):hl.Bytes {
		return null;
	}

	@:hlNative("?ssl", "cert_get_der")
	static function _certGetDer(cert:CertPtr, size:hl.Ref<Int>):hl.Bytes {
		return null;
	}
	#end

	static var checked = false;
	static var supported = false;

	/**
	 * Is the ssl library new enough to do this? There is no way to inspect it
	 * — an absent optional native is simply null — so this CALLS one, and
	 * calls the one that costs nothing: cert_get_der answers null for a null
	 * certificate by design, precisely so it can be used as the probe.
	 * Reaching the answer means the primitives are there; throwing means the
	 * library predates them.
	 *
	 * Cheap on purpose. Generating a key to find out would cost seconds.
	 */
	public static function available():Bool {
		#if jvm
		return true; // Java's own crypto, always there (JvmCrypto)
		#end
		if (checked) return supported;
		checked = true;
		#if hl
		supported = try {
			var size = 0;
			_certGetDer(null, size);
			true;
		} catch (_:Dynamic) false;
		#end
		return supported;
	}

	/**
	 * Generate an RSA key and a self-signed certificate over it, as the two
	 * PEM strings CertStore keeps on disk. Null if this build cannot.
	 *
	 * 2048 bits takes a moment (seconds on a phone) and happens once per
	 * install — call it off the UI thread.
	 */
	public static function makeSelfSigned(commonName:String, days:Int):Null<{key:String, cert:String}> {
		#if hl
		if (!available()) return null;
		return try {
			var k = _keyGenerateRsa(2048);
			if (k == null) return null;
			var keyPem = _keyWritePem(k);
			var certPem = _certWriteSelfSigned(k, @:privateAccess commonName.toUtf8(), days);
			if (keyPem == null || certPem == null) return null;
			// Both come back NUL-terminated from C, which is what fromUTF8 reads.
			{key: @:privateAccess String.fromUTF8(keyPem),
			 cert: @:privateAccess String.fromUTF8(certPem)};
		} catch (_:Dynamic) null;
		#elseif jvm
		return try JvmCrypto.makeSelfSigned(commonName, days) catch (_:Dynamic) null;
		#else
		return null;
		#end
	}

	#if hl
	/** A connected TLS socket's peer certificate, as the DER bytes it arrived
	    as. Null if this build cannot read them back. */
	public static function peerCertificateDer(socket:sys.ssl.Socket):Null<Bytes> {
		#if hl
		if (!available()) return null;
		return try {
			var cert = socket.peerCertificate();
			if (cert == null) return null;
			var size = 0;
			var der = _certGetDer(@:privateAccess cert.__x, size);
			(der == null || size <= 0) ? null : der.toBytes(size);
		} catch (_:Dynamic) null;
		#else
		return null;
		#end
	}
	#end
}
