package tv;

#if jvm
import java.NativeArray;

/*
 * Hand-written externs for the few `javax.net.ssl` types JvmCrypto and
 * TlsSocket use.
 *
 * WHY. Haxe 4.3 reads `java.*` classes out of android.jar but will not
 * resolve anything under `javax.*` from it ("Type not found"), even though
 * the classes are there — and TLS on Java lives entirely in javax.net.ssl.
 * Declaring them here, with the JVM names in @:native, gets the compiler the
 * types; at run time the calls go to Android's own classes as usual.
 *
 * Only what is called is declared. A Java overload not listed here does not
 * exist as far as Haxe knows, so add it with the exact Java signature.
 */

@:native("javax.net.ssl.KeyManager")
extern interface KeyManager {}

@:native("javax.net.ssl.TrustManager")
extern interface TrustManager {}

@:native("javax.net.ssl.X509TrustManager")
extern interface X509TrustManager extends TrustManager {
	function checkClientTrusted(chain:NativeArray<java.security.cert.X509Certificate>, authType:String):Void;
	function checkServerTrusted(chain:NativeArray<java.security.cert.X509Certificate>, authType:String):Void;
	function getAcceptedIssuers():NativeArray<java.security.cert.X509Certificate>;
}

@:native("javax.net.ssl.KeyManagerFactory")
extern class KeyManagerFactory {
	static function getDefaultAlgorithm():String;
	static function getInstance(algorithm:String):KeyManagerFactory;
	function init(store:java.security.KeyStore, password:NativeArray<java.types.Char16>):Void;
	function getKeyManagers():NativeArray<KeyManager>;
}

@:native("javax.net.ssl.SSLContext")
extern class SSLContext {
	static function getInstance(protocol:String):SSLContext;
	function init(keys:NativeArray<KeyManager>, trust:NativeArray<TrustManager>, random:java.security.SecureRandom):Void;
	function getSocketFactory():SSLSocketFactory;
}

@:native("javax.net.ssl.SSLSocketFactory")
extern class SSLSocketFactory {
	/** Layer TLS over a socket that is already connected. */
	function createSocket(socket:java.net.Socket, host:String, port:Int, autoClose:Bool):java.net.Socket;
}

@:native("javax.net.ssl.SSLSession")
extern interface SSLSession {
	function getPeerCertificates():NativeArray<java.security.cert.Certificate>;
}

@:native("javax.net.ssl.SSLSocket")
extern class SSLSocket extends java.net.Socket {
	function startHandshake():Void;
	function getSession():SSLSession;
}
#end
