package tv;

import haxe.crypto.Sha256;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import sys.net.Host;
import sys.thread.Lock;
import tv.Protobuf;

/**
 * Android TV pairing protocol (port 6467), protobuf-over-TLS.
 *
 * Flow:  PairingRequest -> ack -> PairingOption -> option ->
 *        PairingConfiguration -> ack -> [TV shows a 6-char code] ->
 *        PairingSecret (sha256 proof) -> ack. Done.
 *
 * run() blocks, so call it from a background thread. When the TV displays
 * its code, onCodeNeeded fires and run() waits until provideCode() is
 * called (from any thread).
 */
class PairingSession {
	public static inline var PORT = 6467;

	public var serviceName = "com.haxeui.googletvremote";
	public var clientName = "HaxeUI Remote";

	var host:String;
	var certs:CertStore;
	var socket:sys.ssl.Socket;
	var codeLock:Lock = new Lock();
	var code:String;

	public function new(host:String, certs:CertStore) {
		this.host = host;
		this.certs = certs;
	}

	/** Deliver the code the user read off the TV screen. */
	public function provideCode(c:String):Void {
		code = c;
		codeLock.release();
	}

	/** Blocking. Throws a human-readable String on failure. */
	public function run(onCodeNeeded:Void->Void):Void {
		certs.ensurePairableClientCert();
		certs.fetchServerCert(host, PORT);

		socket = new sys.ssl.Socket();
		socket.verifyCert = false; // the TV uses a self-signed certificate
		socket.setCertificate(
			sys.ssl.Certificate.loadFile(certs.clientCertPath),
			sys.ssl.Key.loadFile(certs.clientKeyPath)
		);
		socket.connect(new Host(host), PORT);

		try {
			sendPairingRequest();
			await(11); // PairingRequestAck
			sendOption();
			await(20); // PairingOption
			sendConfiguration();
			await(31); // PairingConfigurationAck -> TV is now showing the code
			onCodeNeeded();
			codeLock.wait();
			sendSecret();
			await(41); // PairingSecretAck -> paired!
			socket.close();
		} catch (e:Dynamic) {
			try socket.close() catch (_:Dynamic) {}
			throw e;
		}
	}

	// ---- outgoing messages -------------------------------------------------

	/** Wrap a payload in the PairingMessage envelope and send it. */
	function send(field:Int, body:ProtoWriter):Void {
		var m = new ProtoWriter();
		m.int32(1, 2); // protocol_version = 2
		m.int32(2, 200); // status = STATUS_OK
		m.msg(field, body);
		ProtoIO.writeFramed(socket.output, m.toBytes());
	}

	function sendPairingRequest():Void {
		var w = new ProtoWriter();
		w.str(1, serviceName);
		w.str(2, clientName);
		send(10, w);
	}

	function sendOption():Void {
		var enc = new ProtoWriter();
		enc.int32(1, 3); // EncodingType HEXADECIMAL
		enc.int32(2, 6); // symbol_length
		var w = new ProtoWriter();
		w.msg(1, enc); // input_encodings
		w.int32(3, 1); // preferred_role = ROLE_TYPE_INPUT
		send(20, w);
	}

	function sendConfiguration():Void {
		var enc = new ProtoWriter();
		enc.int32(1, 3);
		enc.int32(2, 6);
		var w = new ProtoWriter();
		w.msg(1, enc); // encoding
		w.int32(2, 1); // client_role = ROLE_TYPE_INPUT
		send(30, w);
	}

	function sendSecret():Void {
		var w = new ProtoWriter();
		w.bytes(1, computeSecret());
		send(40, w);
	}

	// ---- pairing secret ----------------------------------------------------

	/**
	 * secret = sha256(clientModulus + clientExponent + serverModulus +
	 * serverExponent + nonce), where the TV's 6 hex chars decode to 3 bytes:
	 * byte 0 is a checksum (must equal secret[0]) and bytes 1-2 are the nonce.
	 */
	function computeSecret():Bytes {
		var c = code == null ? "" : StringTools.trim(code).toUpperCase();
		if (!~/^[0-9A-F]{6}$/.match(c))
			throw "The code must be the 6 characters shown on the TV (0-9, A-F)";
		var codeBytes = hexToBytes(c);

		var client = certs.publicKeyFromPem(certs.clientCertPath);
		var server = certs.publicKeyFromPem(certs.serverCertPath);

		var bb = new BytesBuffer();
		bb.add(client.modulus);
		bb.add(client.exponent);
		bb.add(server.modulus);
		bb.add(server.exponent);
		bb.addBytes(codeBytes, 1, codeBytes.length - 1); // nonce only

		var hash = Sha256.make(bb.getBytes());
		if (hash.get(0) != codeBytes.get(0))
			throw "Code check failed - double-check the code and try pairing again";
		return hash;
	}

	static function hexToBytes(s:String):Bytes {
		var out = Bytes.alloc(s.length >> 1);
		for (i in 0...out.length)
			out.set(i, Std.parseInt("0x" + s.substr(i * 2, 2)));
		return out;
	}

	// ---- incoming messages -------------------------------------------------

	/** Read messages until one carrying `field` arrives; throw on bad status. */
	function await(field:Int):Void {
		while (true) {
			var payload = ProtoIO.readFramed(socket.input);
			var r = new ProtoReader(payload);
			var status = 200;
			var foundField = -1;
			while (!r.eof) {
				var t = r.readTag();
				if (t.field == 2 && t.wire == 0) {
					status = r.readVarint();
				} else if (t.wire == 2 && t.field >= 10) {
					foundField = t.field;
					r.readBytes();
				} else {
					r.skip(t.wire);
				}
			}
			if (status != 200) {
				throw switch (status) {
					case 402: "The TV rejected the code (bad secret). Start pairing again.";
					case 401: "The TV rejected the pairing configuration.";
					case 400: "The TV reported a pairing error.";
					default: "Pairing failed with status " + status;
				}
			}
			if (foundField == field) return;
		}
	}
}
