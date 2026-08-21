package tv;

import haxe.io.Bytes;
import sys.net.Host;
import sys.thread.Deque;
import tv.EventBus.TvEvent;
import tv.KeyCode.KeyDirection;
import tv.Protobuf;

/**
 * Android TV remote control protocol (port 6466), protobuf-over-TLS.
 *
 * The TV opens with RemoteConfigure; we answer with our device info, then
 * answer RemoteSetActive and keepalive pings. After the TV sends
 * RemoteStart the session is ready and key presses / app launches can be
 * injected at any time.
 *
 * Threading: ALL socket I/O happens on the session thread (the one that
 * called connect()). The TLS context is not thread-safe, so other threads
 * never touch the socket - sendKey/sendAppLink just enqueue the message and
 * the session thread flushes the queue between short read timeouts (~50ms).
 */
class RemoteSession {
	public static inline var PORT = 6466;

	/** Read timeout = max latency for flushing queued outgoing messages. */
	static inline var READ_TIMEOUT = 0.05;

	/** The TV pings every few seconds; silence this long means a dead link. */
	static inline var IDLE_DISCONNECT = 30.0;

	/**
	 * Silence this long and the link is no longer worth writing to. Several
	 * times the ping cadence, so ordinary jitter does not trip it, but far short
	 * of IDLE_DISCONNECT — that one gives up on the session, this one only says
	 * a caller should reconnect before trusting a write to arrive.
	 */
	public static inline var STALE_SILENCE = 10.0;

	/** Consecutive unparseable frames tolerated before giving up. */
	static inline var MAX_BAD_FRAMES = 5;

	/** Called from the session thread; hand it EventBus.push. */
	public var onEvent:TvEvent->Void;

	public var ready(default, null):Bool = false;

	/**
	 * When we last heard anything from the TV. Written by the session thread,
	 * read by the UI thread to judge whether the link is still there — the TV's
	 * unprompted pings make silence the only delivery signal this protocol
	 * offers, since key injection is never acknowledged.
	 */
	public var lastHeard(default, null):Float = 0;

	var host:String;
	var certs:CertStore;
	var socket:sys.ssl.Socket;
	var outbox:Deque<Bytes> = new Deque<Bytes>();
	var running = false;

	public function new(host:String, certs:CertStore) {
		this.host = host;
		this.certs = certs;
	}

	/** Blocking read/write loop; returns when the connection ends. */
	public function connect():Void {
		certs.ensureClientCert();

		socket = new sys.ssl.Socket();
		socket.verifyCert = false;
		socket.setCertificate(
			sys.ssl.Certificate.loadFile(certs.clientCertPath),
			sys.ssl.Key.loadFile(certs.clientKeyPath)
		);
		socket.connect(new Host(host), PORT);
		socket.setTimeout(READ_TIMEOUT);
		running = true;

		var chunk = Bytes.alloc(8192);
		var pending = Bytes.alloc(0);
		lastHeard = Sys.time();
		var badFrames = 0;

		try {
			while (running) {
				flushOutbox();

				var n = 0;
				try {
					n = socket.input.readBytes(chunk, 0, chunk.length);
				} catch (e:haxe.io.Eof) {
					throw e;
				} catch (e:Dynamic) {
					n = 0; // read timeout - loop around to flush writes
				}

				if (n > 0) {
					lastHeard = Sys.time();
					var merged = Bytes.alloc(pending.length + n);
					merged.blit(0, pending, 0, pending.length);
					merged.blit(pending.length, chunk, 0, n);
					pending = merged;

					// extract every complete frame currently buffered
					var pos = 0;
					while (true) {
						var len = readVarintAt(pending, pos);
						if (len == null) break; // incomplete length prefix
						if (len.next + len.value > pending.length) break; // incomplete frame
						var frame = pending.sub(len.next, len.value);
						pos = len.next + len.value;
						try {
							handleMessage(frame);
							badFrames = 0;
						} catch (e:Dynamic) {
							if (++badFrames > MAX_BAD_FRAMES)
								throw "Protocol stream desynchronized (" + Std.string(e) + ")";
						}
					}
					if (pos > 0) pending = pending.sub(pos, pending.length - pos);
				} else if (Sys.time() - lastHeard > IDLE_DISCONNECT) {
					throw "No data from the TV for " + IDLE_DISCONNECT + "s - connection lost";
				}
			}
		} catch (e:haxe.io.Eof) {
			if (running) emit(Disconnected("the TV closed the connection - if this happened right away, you may need to pair first"));
		} catch (e:Dynamic) {
			if (running) emit(Disconnected(Std.string(e)));
		}
		running = false;
		ready = false;
		try socket.close() catch (_:Dynamic) {}
	}

	public function close():Void {
		running = false;
		ready = false;
		try socket.close() catch (_:Dynamic) {}
	}

	// ---- public control API (thread-safe: only enqueues) ---------------------

	/**
	 * Ready, and heard from recently enough to be worth writing to. A socket
	 * killed while the app was backgrounded still accepts writes — the kernel
	 * buffers them and reports success — so `ready` on its own is no evidence
	 * the TV is still listening.
	 */
	public function looksAlive():Bool {
		return ready && Sys.time() - lastHeard < STALE_SILENCE;
	}

	/**
	 * Inject a key press. Returns false if the session is not ready, i.e. the
	 * socket is up but the TV has not sent RemoteStart yet — anything written
	 * before that point is dropped on the floor, so the caller has to hold on
	 * to the press rather than believe it was delivered.
	 */
	public function sendKey(keyCode:Int, direction:Int = KeyDirection.SHORT):Bool {
		if (!ready) return false;
		var inject = new ProtoWriter();
		inject.int32(1, keyCode);
		inject.int32(2, direction);
		var m = new ProtoWriter();
		m.msg(10, inject); // remote_key_inject
		return enqueue(m);
	}

	/** Launch an app via deep link, e.g. "https://www.youtube.com/tv". */
	public function sendAppLink(link:String):Bool {
		if (!ready) return false;
		var req = new ProtoWriter();
		req.str(1, link);
		var m = new ProtoWriter();
		m.msg(90, req); // remote_app_link_launch_request
		return enqueue(m);
	}

	function enqueue(m:ProtoWriter):Bool {
		if (!running) return false;
		outbox.add(m.toBytes());
		return true;
	}

	/** Session thread only. */
	function flushOutbox():Void {
		while (true) {
			var payload = outbox.pop(false);
			if (payload == null) break;
			ProtoIO.writeFramed(socket.output, payload);
		}
	}

	/** Parse a varint at pos; null if the buffer ends mid-varint. */
	static function readVarintAt(b:Bytes, pos:Int):Null<{value:Int, next:Int}> {
		var result = 0;
		var shift = 0;
		var p = pos;
		while (true) {
			if (p >= b.length) return null;
			var byte = b.get(p++);
			result |= (byte & 0x7F) << shift;
			if ((byte & 0x80) == 0) return {value: result, next: p};
			shift += 7;
			if (shift > 35) throw "Corrupt frame length";
		}
	}

	// ---- protocol handling ----------------------------------------------------

	function handleMessage(payload:Bytes):Void {
		var r = new ProtoReader(payload);
		while (!r.eof) {
			var t = r.readTag();
			if (t.wire != 2) {
				r.skip(t.wire);
				continue;
			}
			switch (t.field) {
				case 1: // remote_configure -> reply with our device info
					r.readBytes();
					sendConfigure();
				case 2: // remote_set_active
					r.readBytes();
					sendSetActive();
				case 8: // remote_ping_request -> echo val1 back
					var pr = new ProtoReader(r.readBytes());
					var val = 0;
					while (!pr.eof) {
						var pt = pr.readTag();
						if (pt.field == 1 && pt.wire == 0) val = pr.readVarint();
						else pr.skip(pt.wire);
					}
					sendPingResponse(val);
				case 40: // remote_start -> session is ready
					r.readBytes();
					if (!ready) {
						ready = true;
						emit(Connected);
					}
				case 50: // remote_set_volume_level
					parseVolume(new ProtoReader(r.readBytes()));
				case 3: // remote_error
					r.readBytes();
					emit(Log("The TV reported a protocol error"));
				default:
					r.skip(t.wire);
			}
		}
	}

	function parseVolume(r:ProtoReader):Void {
		var level = 0, max = 0, muted = false;
		while (!r.eof) {
			var t = r.readTag();
			switch (t.field) {
				case 6 if (t.wire == 0): max = r.readVarint();
				case 7 if (t.wire == 0): level = r.readVarint();
				case 8 if (t.wire == 0): muted = r.readVarint() != 0;
				default: r.skip(t.wire);
			}
		}
		emit(Volume(level, max, muted));
	}

	function sendConfigure():Void {
		var info = new ProtoWriter();
		info.str(1, "HaxeUI Remote"); // model
		info.str(2, "HaxeUI"); // vendor
		info.int32(3, 1);
		info.str(4, "1");
		info.str(5, "com.haxeui.googletvremote"); // package_name
		info.str(6, "1.0.0"); // app_version
		var cfg = new ProtoWriter();
		cfg.int32(1, 622); // code1
		cfg.msg(2, info);
		var m = new ProtoWriter();
		m.msg(1, cfg); // remote_configure
		enqueue(m);
	}

	function sendSetActive():Void {
		var sa = new ProtoWriter();
		sa.int32(1, 622);
		var m = new ProtoWriter();
		m.msg(2, sa); // remote_set_active
		enqueue(m);
	}

	function sendPingResponse(val:Int):Void {
		var pr = new ProtoWriter();
		pr.int32(1, val);
		var m = new ProtoWriter();
		m.msg(9, pr); // remote_ping_response
		enqueue(m);
	}

	inline function emit(e:TvEvent):Void {
		if (onEvent != null) onEvent(e);
	}
}
