package ui;

import haxe.ui.Toolkit;
import haxe.ui.containers.VBox;
import haxe.ui.util.Timer;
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

@:build(haxe.ui.ComponentBuilder.build("assets/main-view.xml"))
class MainView extends VBox {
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
	var eventTimer:Timer;
	var scanning:Bool = false;
	var lastTargetIp:String = null;
	var knownIps:Map<String, Bool> = new Map();
	var names:Map<String, String> = new Map();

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
		eventTimer = new Timer(50, pollEvents);
		wire();
		// HaxeUI focuses the first field as soon as the screen is up. Left
		// alone that is an invisible focus with a caret in it, and the first
		// tap on the field only takes it away again — which reads exactly like
		// the field not responding. Start with nothing focused instead.
		Toolkit.callLater(() -> if (ipField.focus) ipField.focus = false);
		if (certInitError != null) {
			statusLabel.text = certInitError;
		}

		// restore previously used TVs
		var st = Settings.load();
		for (tv in st.tvs) addTv(tv.name, tv.ip);
		if (st.lastIp != null && st.lastIp != "") {
			ipField.text = st.lastIp;
			startConnect(); // auto-connect to the last used TV
		}
	}

	/** Add a TV to the dropdown (deduplicated by IP). */
	function addTv(name:String, ip:String):Void {
		if (name != null && name != "") names.set(ip, name);
		if (knownIps.exists(ip)) return;
		knownIps.set(ip, true);
		foundDropdown.dataSource.add({text: name + "  (" + ip + ")", ip: ip});
		foundBox.hidden = false;
	}

	function wire():Void {
		// Android shows no keyboard unless SDL is told to ask for one.
		SoftKeyboard.attach(ipField);
		SoftKeyboard.attach(codeField);

		scanBtn.onClick = _ -> startScan();
		foundDropdown.onChange = _ -> {
			var item:Dynamic = foundDropdown.selectedItem;
			if (item != null && item.ip != null) ipField.text = item.ip;
		};
		pairBtn.onClick = _ -> startPairing();
		codeSubmitBtn.onClick = _ -> submitCode();
		connectBtn.onClick = _ -> startConnect();
		headerLabel.onClick = _ -> connectionBox.hidden = !connectionBox.hidden;

		powerBtn.onClick = _ -> key(KeyCode.POWER);
		inputBtn.onClick = _ -> key(KeyCode.TV_INPUT);
		assistBtn.onClick = _ -> key(KeyCode.ASSIST);
		settingsBtn.onClick = _ -> key(KeyCode.SETTINGS);

		upBtn.onClick = _ -> key(KeyCode.DPAD_UP);
		downBtn.onClick = _ -> key(KeyCode.DPAD_DOWN);
		leftBtn.onClick = _ -> key(KeyCode.DPAD_LEFT);
		rightBtn.onClick = _ -> key(KeyCode.DPAD_RIGHT);
		okBtn.onClick = _ -> key(KeyCode.DPAD_CENTER);

		backBtn.onClick = _ -> key(KeyCode.BACK);
		homeBtn.onClick = _ -> key(KeyCode.HOME);
		muteBtn.onClick = _ -> key(KeyCode.VOLUME_MUTE);

		volDownBtn.onClick = _ -> key(KeyCode.VOLUME_DOWN);
		volUpBtn.onClick = _ -> key(KeyCode.VOLUME_UP);
		chDownBtn.onClick = _ -> key(KeyCode.CHANNEL_DOWN);
		chUpBtn.onClick = _ -> key(KeyCode.CHANNEL_UP);

		rewBtn.onClick = _ -> key(KeyCode.MEDIA_REWIND);
		playBtn.onClick = _ -> key(KeyCode.MEDIA_PLAY_PAUSE);
		ffBtn.onClick = _ -> key(KeyCode.MEDIA_FAST_FORWARD);

		youtubeBtn.onClick = _ -> app("https://www.youtube.com/tv");
		netflixBtn.onClick = _ -> app("https://www.netflix.com/title");
		primeBtn.onClick = _ -> app("https://app.primevideo.com");
		disneyBtn.onClick = _ -> app("https://www.disneyplus.com");
		appleTvBtn.onClick = _ -> app("https://tv.apple.com");
		hboBtn.onClick = _ -> app("https://play.max.com");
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
				if (ipField.text == null || StringTools.trim(ipField.text) == "")
					ipField.text = ip;
				statusLabel.text = "Found: " + name + " (" + ip + ")";
			case ScanFinished:
				scanning = false;
				statusLabel.text = foundDropdown.dataSource.size == 0
					? "No TVs found - make sure the TV is on, or type the IP manually"
					: "Scan done - pick a TV, then Pair (first time) or Connect";
			case Log(message):
				statusLabel.text = message;
		}
	}
}
