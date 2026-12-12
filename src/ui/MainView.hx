package ui;

import haxe.ui.containers.Box;
import haxe.ui.core.Backend;
import haxe.ui.events.PointerEvent;
import haxe.ui.events.UIEvent;
import sys.thread.Thread;
import tv.CertStore;
import tv.Discovery;
import tv.EventBus;
import tv.KeyCode;
import tv.PairingSession;
import tv.RemoteSession;
import tv.Settings;

/** A button press held over a reconnect so it can be replayed. */
private enum PendingAction {
	KeyPress(code:Int);
	AppLink(link:String);
}

/** A row of the found-TVs dropdown: `text` is what the list shows. */
private typedef FoundTv = {text:String, ip:String};

// The path is from this file's own folder.
@:xml("../../assets/main-view.xml")
class MainView extends Box {
	/** How long a held press stays worth replaying once the link is back. */
	static inline var PENDING_TTL = 10.0;

	/**
	 * A drop this soon after a write means the TV never saw it. A backstop only:
	 * looksAlive() already keeps presses out of sockets that have gone quiet, so
	 * this covers the narrow case of a link dying between the TV's last ping and
	 * our write.
	 */
	static inline var SEND_GRACE = 2.0;

	/** A connect attempt this old is written off so a press can retry it. */
	static inline var CONNECT_TIMEOUT = 15.0;

	var certs:CertStore;
	var pairing:PairingSession;
	var remote:RemoteSession;
	/** Stops the poll of the protocol threads' events. */
	var stopPolling:Void->Void;
	var scanning:Bool = false;
	var lastTargetIp:String = null;
	var knownIps:Map<String, Bool> = new Map();
	var names:Map<String, String> = new Map();
	/** What the found-TVs dropdown lists. It is handed the array again on every change. */
	var foundTvs:Array<FoundTv> = [];

	var pending:PendingAction = null;
	var pendingAt:Float = 0;
	var pendingSent:Bool = false;
	var pendingRetried:Bool = false;
	var connecting:Bool = false;
	var connectStartedAt:Float = 0;

	/** Bumped per connect so a dead session's events cannot bury a live one. */
	var sessionSeq:Int = 0;

	public function new() {
		super();
		var certInitError:String = null;
		try {
			certs = new CertStore();
		} catch (e:Dynamic) {
			certs = null;
			certInitError = "Certificate storage unavailable: " + Std.string(e);
		}
		// Once a tick of the toolkit's event loop, which is once a frame: the
		// queue is empty nearly every time, and a press's answer is never
		// more than a frame late.
		stopPolling = Backend.instance.eventLoop.onTickInterval(1, pollEvents);
		wire();
		if (certInitError != null) {
			statusLabel.text = certInitError;
		}

		// restore previously used TVs
		var st = Settings.load();
		for (tv in st.tvs) addTv(tv.name, tv.ip);
		if (st.lastIp != null && st.lastIp != "") {
			ipField.text = st.lastIp;
			showCurrentTv();
			startConnect(); // auto-connect to the last used TV
		}
	}

	/** Add a TV to the dropdown (deduplicated by IP). */
	function addTv(name:String, ip:String):Void {
		if (name != null && name != "") names.set(ip, name);
		if (knownIps.exists(ip)) return;
		knownIps.set(ip, true);
		foundTvs.push({text: name + "  (" + ip + ")", ip: ip});
		foundDropdown.items = foundTvs.copy();
		foundBox.hidden = false;
		showCurrentTv();
	}

	/** Show the TV the IP field names as the dropdown's pick, when it is one of the list's. */
	function showCurrentTv():Void {
		var ip = ipField.text == null ? "" : StringTools.trim(ipField.text);
		for (i in 0...foundTvs.length) {
			if (foundTvs[i].ip == ip) {
				if (foundDropdown.selectedIndex != i) foundDropdown.selectedIndex = i;
				return;
			}
		}
	}

	function wire():Void {
		// A button's press is its Trigger, whether a finger, the mouse or the
		// keyboard made it. A label is not a button: it is tapped.
		scanBtn.on(UIEvent.Trigger, _ -> startScan());
		foundDropdown.on(UIEvent.Changed, _ -> {
			var item:FoundTv = foundDropdown.selectedItem;
			if (item != null && item.ip != null && item.ip != ipField.text) ipField.text = item.ip;
		});
		pairBtn.on(UIEvent.Trigger, _ -> startPairing());
		codeSubmitBtn.on(UIEvent.Trigger, _ -> submitCode());
		connectBtn.on(UIEvent.Trigger, _ -> startConnect());
		headerLabel.on(PointerEvent.Tap, _ -> connectionBox.hidden = !connectionBox.hidden);

		powerBtn.on(UIEvent.Trigger, _ -> key(KeyCode.POWER));
		inputBtn.on(UIEvent.Trigger, _ -> key(KeyCode.TV_INPUT));
		assistBtn.on(UIEvent.Trigger, _ -> key(KeyCode.ASSIST));
		settingsBtn.on(UIEvent.Trigger, _ -> key(KeyCode.SETTINGS));

		upBtn.on(UIEvent.Trigger, _ -> key(KeyCode.DPAD_UP));
		downBtn.on(UIEvent.Trigger, _ -> key(KeyCode.DPAD_DOWN));
		leftBtn.on(UIEvent.Trigger, _ -> key(KeyCode.DPAD_LEFT));
		rightBtn.on(UIEvent.Trigger, _ -> key(KeyCode.DPAD_RIGHT));
		okBtn.on(UIEvent.Trigger, _ -> key(KeyCode.DPAD_CENTER));

		backBtn.on(UIEvent.Trigger, _ -> key(KeyCode.BACK));
		homeBtn.on(UIEvent.Trigger, _ -> key(KeyCode.HOME));
		muteBtn.on(UIEvent.Trigger, _ -> key(KeyCode.VOLUME_MUTE));

		volDownBtn.on(UIEvent.Trigger, _ -> key(KeyCode.VOLUME_DOWN));
		volUpBtn.on(UIEvent.Trigger, _ -> key(KeyCode.VOLUME_UP));
		chDownBtn.on(UIEvent.Trigger, _ -> key(KeyCode.CHANNEL_DOWN));
		chUpBtn.on(UIEvent.Trigger, _ -> key(KeyCode.CHANNEL_UP));

		rewBtn.on(UIEvent.Trigger, _ -> key(KeyCode.MEDIA_REWIND));
		playBtn.on(UIEvent.Trigger, _ -> key(KeyCode.MEDIA_PLAY_PAUSE));
		ffBtn.on(UIEvent.Trigger, _ -> key(KeyCode.MEDIA_FAST_FORWARD));

		youtubeBtn.on(UIEvent.Trigger, _ -> app("https://www.youtube.com/tv"));
		netflixBtn.on(UIEvent.Trigger, _ -> app("https://www.netflix.com/title"));
		primeBtn.on(UIEvent.Trigger, _ -> app("https://app.primevideo.com"));
		disneyBtn.on(UIEvent.Trigger, _ -> app("https://www.disneyplus.com"));
		appleTvBtn.on(UIEvent.Trigger, _ -> app("https://tv.apple.com"));
		hboBtn.on(UIEvent.Trigger, _ -> app("https://play.max.com"));
		tvBtn.on(UIEvent.Trigger, _ -> key(KeyCode.TV));
	}

	// ---- actions -------------------------------------------------------------

	function tvIp():Null<String> {
		var ip = ipField.text == null ? "" : StringTools.trim(ipField.text);
		if (ip == "") {
			statusLabel.text = "Enter your TV's IP address first (TV: Settings > Network)";
			return null;
		}
		return ip;
	}

	function startScan():Void {
		if (scanning) return;
		scanning = true;
		statusLabel.text = "Scanning for Google TVs (about 6 seconds)...";
		var hints = [for (ip in knownIps.keys()) ip];
		Thread.create(() -> {
			try {
				Discovery.scan(6.0, hints, certs, (name, ip) -> EventBus.push(TvFound(name, ip)));
			} catch (e:Dynamic) {
				EventBus.push(Log("Scan failed: " + Std.string(e)));
			}
			EventBus.push(ScanFinished);
		});
	}

	function startPairing():Void {
		if (certs == null) {
			statusLabel.text = "Cannot pair: certificate storage is unavailable on this device.";
			return;
		}
		var ip = tvIp();
		if (ip == null) return;
		statusLabel.text = "Pairing with " + ip + "...";
		pairingBox.hidden = true;
		lastTargetIp = ip;
		var p = new PairingSession(ip, certs);
		pairing = p;
		Thread.create(() -> {
			try {
				p.run(() -> EventBus.push(PairingCodeNeeded));
				EventBus.push(Paired);
			} catch (e:Dynamic) {
				EventBus.push(PairingFailed(Std.string(e)));
			}
		});
	}

	function submitCode():Void {
		if (pairing == null) return;
		statusLabel.text = "Checking code...";
		pairingBox.hidden = true;
		pairing.provideCode(codeField.text == null ? "" : codeField.text);
	}

	function startConnect():Void {
		if (certs == null) {
			statusLabel.text = "Cannot connect: certificate storage is unavailable on this device.";
			return;
		}
		var ip = tvIp();
		if (ip == null) return;
		if (remote != null) {
			remote.close();
			remote = null;
		}
		statusLabel.text = "Connecting to " + ip + "...";
		lastTargetIp = ip;
		connecting = true;
		connectStartedAt = Sys.time();
		var gen = ++sessionSeq;
		var r = new RemoteSession(ip, certs);
		r.onEvent = e -> if (gen == sessionSeq) EventBus.push(e);
		remote = r;
		Thread.create(() -> {
			try {
				r.connect();
			} catch (e:Dynamic) {
				if (gen == sessionSeq) EventBus.push(Disconnected(Std.string(e)));
			}
		});
	}

	/**
	 * Make sure a connect attempt is in flight. Returns false when there is
	 * nothing to connect to (no IP, no certificate store), in which case
	 * startConnect has already explained why on the status line.
	 */
	function ensureConnecting():Bool {
		if (connecting && Sys.time() - connectStartedAt < CONNECT_TIMEOUT) return true;
		startConnect();
		return connecting;
	}

	/** Persist the TV we just successfully paired with / connected to. */
	function rememberCurrentTv():Void {
		if (lastTargetIp == null) return;
		var name = names.exists(lastTargetIp) ? names.get(lastTargetIp) : "Android TV";
		Settings.remember(name, lastTargetIp);
		addTv(name, lastTargetIp);
	}

	function key(code:Int):Void {
		perform(KeyPress(code));
	}

	function app(link:String):Void {
		perform(AppLink(link));
	}

	/**
	 * Press a button. The session is routinely gone when the user expects it to
	 * be there — the app was restarted and the auto-connect is still shaking
	 * hands, or it was backgrounded long enough for the TV to hang up. Rather
	 * than telling them to press Connect, hold the press, reconnect, and replay
	 * it when the session comes up (see flushPending / the Disconnected case).
	 */
	function perform(action:PendingAction):Void {
		pending = action;
		pendingAt = Sys.time();
		pendingRetried = false;
		pendingSent = send(action);
		if (pendingSent) return;
		if (!ensureConnecting()) {
			pending = null;
			return;
		}
		statusLabel.text = "Reconnecting - your press will be sent when it is up...";
	}

	/**
	 * Write only to a session the TV has been heard on recently. Key injection
	 * is never acknowledged, so a stale link is indistinguishable from a working
	 * one at the moment of the write — checking first is the only way to keep a
	 * press out of a socket that is already gone.
	 */
	function send(action:PendingAction):Bool {
		if (remote == null || !remote.looksAlive()) return false;
		return switch (action) {
			case KeyPress(code): remote.sendKey(code);
			case AppLink(link): remote.sendAppLink(link);
		}
	}

	/** Replay the held press now that the session is ready. */
	function flushPending():Void {
		if (pending == null) return;
		if (pendingSent || Sys.time() - pendingAt > PENDING_TTL) {
			pending = null;
			return;
		}
		pendingSent = send(pending);
	}

	/**
	 * A held press is worth another go only if it never made it out, or if the
	 * link died so soon after the write that the TV cannot have acted on it.
	 * One retry, so a genuinely unreachable TV does not loop.
	 */
	function shouldRetryPending():Bool {
		if (pending == null || pendingRetried) return false;
		var age = Sys.time() - pendingAt;
		return pendingSent ? age < SEND_GRACE : age < PENDING_TTL;
	}

	// ---- events from protocol threads ----------------------------------------

	function pollEvents():Void {
		var e = EventBus.poll();
		while (e != null) {
			handleEvent(e);
			e = EventBus.poll();
		}
	}

	function handleEvent(e:TvEvent):Void {
		switch (e) {
			case PairingCodeNeeded:
				connectionBox.hidden = false;
				statusLabel.text = "Enter the code shown on your TV";
				pairingBox.hidden = false;
			case Paired:
				connectionBox.hidden = false;
				statusLabel.text = "Paired! Now press Connect";
				pairingBox.hidden = true;
				rememberCurrentTv();
			case PairingFailed(reason):
				connectionBox.hidden = false;
				statusLabel.text = "Pairing failed: " + reason;
				pairingBox.hidden = true;
			case Connected:
				connecting = false;
				connectionBox.hidden = true;
				statusLabel.text = "Connected to " + ipField.text;
				rememberCurrentTv();
				flushPending();
			case Disconnected(reason):
				remote = null;
				connecting = false;
				connectionBox.hidden = false;
				if (shouldRetryPending()) {
					pendingRetried = true;
					pendingSent = false;
					if (ensureConnecting()) {
						statusLabel.text = "Connection dropped - reconnecting to send your press...";
						return;
					}
				}
				pending = null;
				statusLabel.text = "Disconnected: " + reason;
			case Volume(level, max, muted):
				volumeLabel.text = muted ? "Volume: muted" : "Volume: " + level + " / " + max;
			case TvFound(name, ip):
				addTv(name, ip);
				if (ipField.text == null || StringTools.trim(ipField.text) == "") {
					ipField.text = ip;
					showCurrentTv();
				}
				statusLabel.text = "Found: " + name + " (" + ip + ")";
			case ScanFinished:
				scanning = false;
				statusLabel.text = foundTvs.length == 0
					? "No TVs found - make sure the TV is on, or type the IP manually"
					: "Scan done - pick a TV, then Pair (first time) or Connect";
			case Log(message):
				statusLabel.text = message;
		}
	}
}
