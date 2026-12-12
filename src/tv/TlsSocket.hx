package tv;

import haxe.io.Bytes;
import haxe.io.Input;
import haxe.io.Output;

/**
 * A TLS client connection that presents our client certificate and accepts
 * whatever the TV presents — the protocol's own terms: the TV's certificate is
 * self-signed and is the thing being identified, so there is nothing to verify
 * it against (pairing hashes its public key instead).
 *
 * WHY THIS EXISTS. Haxe's `sys.ssl` is implemented where Haxe ships its own
 * TLS library (HashLink, C++, Neko, the interpreter), and not at all on the
 * JVM. The android-widgets build is JVM, and Android's own `javax.net.ssl`
 * does the same job, so this is the one place that knows which is underneath.
 *
 * Reads behave the same on both: a read timeout throws something that is NOT
 * haxe.io.Eof, and the far end closing throws Eof — RemoteSession's loop tells
 * the two apart.
 */
class TlsSocket {
	public var input(default, null):Input;
	public var output(default, null):Output;

	#if jvm
	var socket:JavaxSsl.SSLSocket;
	#else
	var socket:sys.ssl.Socket;
	#end

	function new() {}

	/**
	 * Connect and complete the handshake. With `certs` null no client
	 * certificate is offered (Discovery's fallback probe). Throws on failure.
	 * `timeoutSec` bounds the connect and the handshake; reads afterwards
	 * block until setTimeout says otherwise.
	 */
	public static function connect(host:String, port:Int, certs:Null<CertStore>, timeoutSec:Float = 10.0):TlsSocket {
		var t = new TlsSocket();
		#if jvm
		var ms = Std.int(timeoutSec * 1000);
		var raw = new java.net.Socket();
		try {
			raw.connect(new java.net.InetSocketAddress(host, port), ms);
			raw.setSoTimeout(ms); // the handshake's reads
			raw.setTcpNoDelay(true);
			var ssl:JavaxSsl.SSLSocket = cast JvmCrypto.context(certs).getSocketFactory().createSocket(raw, host, port, true);
			ssl.startHandshake();
			ssl.setSoTimeout(0);
			t.socket = ssl;
		} catch (e:Dynamic) {
			try raw.close() catch (_:Dynamic) {}
			throw e;
		}
		t.input = new java.io.NativeInput(t.socket.getInputStream());
		t.output = new java.io.NativeOutput(t.socket.getOutputStream());
		#else
		var s = new sys.ssl.Socket();
		s.verifyCert = false;
		if (certs != null)
			s.setCertificate(
				sys.ssl.Certificate.loadFile(certs.clientCertPath),
				sys.ssl.Key.loadFile(certs.clientKeyPath)
			);
		s.connect(new sys.net.Host(host), port);
		t.socket = s;
		t.input = s.input;
		t.output = s.output;
		#end
		return t;
	}

	/** Seconds a read may wait before it throws (not Eof). */
	public function setTimeout(sec:Float):Void {
		#if jvm
		socket.setSoTimeout(Std.int(sec * 1000));
		#else
		socket.setTimeout(sec);
		#end
	}

	/** What the TV presented, as DER; null if this build cannot say. */
	public function peerCertificateDer():Null<Bytes> {
		#if jvm
		var chain = socket.getSession().getPeerCertificates();
		return chain.length == 0 ? null : Bytes.ofData(chain[0].getEncoded());
		#elseif hl
		return NativeCrypto.peerCertificateDer(socket);
		#else
		return null;
		#end
	}

	public function close():Void {
		try socket.close() catch (_:Dynamic) {}
	}
}
