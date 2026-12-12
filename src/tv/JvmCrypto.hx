package tv;

#if jvm
import haxe.io.Bytes;
import java.NativeArray;
import java.security.KeyFactory;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.SecureRandom;
import java.security.Signature;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.security.spec.PKCS8EncodedKeySpec;
import tv.JavaxSsl;
import sys.io.File;

/**
 * The JVM's half of what NativeCrypto does in C on HashLink: an RSA key and a
 * self-signed certificate over it, and the TLS context that presents them.
 *
 * The key and the signature are Java's (`KeyPairGenerator`, `Signature`).
 * The certificate between them is written by hand with Der, because Android
 * has no public certificate builder (the JDK's `sun.security.x509` is not
 * there). It is the same certificate the C writes: v3, a random positive
 * serial, CN as the whole subject, valid from a day ago.
 *
 * Files are PEM, as everywhere else: the certificate as CERTIFICATE (which
 * CertStore's DER walker reads for the pairing hash) and the key as PKCS#8
 * PRIVATE KEY, which is what Java reads back.
 */
class JvmCrypto {
	static inline var SHA256_WITH_RSA = "1.2.840.113549.1.1.11";
	static inline var COMMON_NAME = "2.5.4.3";

	public static function makeSelfSigned(commonName:String, days:Int):{key:String, cert:String} {
		var gen = KeyPairGenerator.getInstance("RSA");
		gen.initialize(2048);
		var pair = gen.generateKeyPair();

		var serial = Bytes.alloc(16);
		new SecureRandom().nextBytes(serial.getData());
		serial.set(0, serial.get(0) & 0x7F); // a positive INTEGER
		if (serial.get(0) == 0) serial.set(0, 1);

		var algorithm = Der.seq([Der.oid(SHA256_WITH_RSA), Der.nul()]);
		var name = Der.seq([Der.set([Der.seq([Der.oid(COMMON_NAME), Der.utf8(commonName)])])]);
		var now = Sys.time();
		var tbs = Der.seq([
			Der.explicit(0, Der.smallInt(2)), // v3
			Der.int(serial),
			algorithm,
			name, // issuer: self-signed
			Der.seq([Der.utcTime(now - 24 * 60 * 60), Der.utcTime(now + days * 24.0 * 60 * 60)]),
			name, // subject
			Bytes.ofData(pair.getPublic().getEncoded()) // SubjectPublicKeyInfo, already DER
		]);

		var signer = Signature.getInstance("SHA256withRSA");
		signer.initSign(pair.getPrivate());
		signer.update(java(tbs));
		var signature = Bytes.ofData(signer.sign());

		var cert = Der.seq([tbs, algorithm, Der.bitString(signature)]);
		return {
			key: Der.pem("PRIVATE KEY", Bytes.ofData(pair.getPrivate().getEncoded())),
			cert: Der.pem("CERTIFICATE", cert)
		};
	}

	/**
	 * A TLS context that offers our certificate (when `certs` is given) and
	 * takes the TV's on trust. A fresh one per connection: the files are tiny,
	 * and a cached one would outlive a certificate that pairing replaced.
	 */
	public static function context(certs:Null<CertStore>):SSLContext {
		var keyManagers = null;
		if (certs != null) {
			var keyDer = Der.fromPem(File.getContent(certs.clientKeyPath), "PRIVATE KEY");
			if (keyDer == null)
				throw "The client key is not a PKCS#8 PRIVATE KEY (" + certs.clientKeyPath + ")";
			var key = KeyFactory.getInstance("RSA").generatePrivate(new PKCS8EncodedKeySpec(java(keyDer)));
			var certDer = Der.fromPem(File.getContent(certs.clientCertPath), "CERTIFICATE");
			var cert = CertificateFactory.getInstance("X.509")
				.generateCertificate(new java.io.ByteArrayInputStream(java(certDer)));

			var store = KeyStore.getInstance(KeyStore.getDefaultType());
			store.load(null, null);
			var chain = new NativeArray<java.security.cert.Certificate>(1);
			chain[0] = cert;
			var password = new NativeArray<java.types.Char16>(0);
			store.setKeyEntry("client", key, password, chain);
			var kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
			kmf.init(store, password);
			keyManagers = kmf.getKeyManagers();
		}
		var trust = new NativeArray<TrustManager>(1);
		trust[0] = new TrustAnyServer();
		var ctx = SSLContext.getInstance("TLS");
		ctx.init(keyManagers, trust, null);
		return ctx;
	}

	/** Bytes as exactly the Java byte[] they hold: a Bytes' backing array may
	    be longer than the Bytes, and Java APIs read the whole array. */
	static function java(b:Bytes):haxe.io.BytesData {
		var data = b.getData();
		return data.length == b.length ? data : b.sub(0, b.length).getData();
	}
}

/** The TV's certificate is self-signed and is what pairing identifies, so a
    server certificate is taken as it comes. Never used for anything but the TV. */
private class TrustAnyServer implements X509TrustManager {
	public function new() {}

	public function checkClientTrusted(chain:NativeArray<X509Certificate>, authType:String):Void {}

	public function checkServerTrusted(chain:NativeArray<X509Certificate>, authType:String):Void {}

	public function getAcceptedIssuers():NativeArray<X509Certificate> {
		return new NativeArray<X509Certificate>(0);
	}
}
#end
