import haxe.ui.Toolkit;

/**
 * One design canvas, scaled to whatever screen it lands on.
 *
 * The layout in assets/main-view.xml is written once against a 380x780 phone
 * (BASE_W x BASE_H — the same numbers the desktop build's `-D windowSize` opens
 * at, so the exe previews the phone). Every fixed size in it — the 44px button
 * rows, the 74x58 D-pad cells, the 22px title — is in those design units, and
 * this multiplies the lot by one factor so the remote is the same shape and the
 * same fraction of the screen on a 720p phone as on a 1440p one.
 *
 * WHY IT IS COMPUTED AND NOT ASKED FOR. HaxeUI can pick a scale itself
 * (Toolkit.autoScale, from Screen.dpi), but on HashLink the DPI it reads is
 * `hxd.System.screenDPI`, which is a stub returning a flat 72 on every device —
 * so autoScale always answers 1 and the UI draws at design size in physical
 * pixels: 44 real pixels for a button row on a 2244-pixel-tall phone. The old
 * fix here was a hard-coded `Toolkit.scale = 2` for Android, which is the same
 * bug with a bigger constant — right on one device, too small on a tall 1080p
 * phone, too big on a 720p one. The device's own pixel dimensions are known and
 * exact, so the factor comes from those instead.
 *
 * HEIGHT DRIVES IT, like JoeClash's Const.init: the remote is a column of rows,
 * so filling the screen top to bottom is what makes it look right, and the rows
 * are all `width="100%"` so they take whatever width is left. The one thing
 * that cannot shrink freely is the D-pad (three 74-unit cells plus padding), so
 * the factor is capped at whatever keeps MIN_W design units of width — which
 * only bites in landscape and on unusually wide screens.
 *
 * BASE_H IS TALLER THAN THE LAYOUT, by about a tenth, and that slack is load
 * bearing: the found-TVs dropdown and the pairing-code row start hidden and
 * push everything below them down when they appear, and the status line can
 * wrap to a second line. Nothing here scrolls, so what does not fit is simply
 * off the bottom — measure the worst case (both rows shown) before spending it.
 */
class Scale {
	/** The design canvas the XML layout is written against. */
	public static inline var BASE_W = 380;
	public static inline var BASE_H = 780;

	/** Narrowest the layout is laid out at: the D-pad grid (3x74 + spacing)
	    plus the vbox padding, with room to spare for the top button row. */
	static inline var MIN_W = 340.0;

	/** A screen SMALLER than the design canvas is shrunk to fit rather than
	    left to run off the bottom — no phone is, but a desktop window can be.
	    Above MAX is no screen that exists. */
	static inline var MIN = 0.5;
	static inline var MAX = 8.0;

	/** What was applied, once resolved. */
	public static var factor(default, null):Float = 1.0;

	/**
	 * Read the window and scale the toolkit to it.
	 *
	 * Must run AFTER heaps has made the window (there is no size before that)
	 * and BEFORE the first component is built: the backend reads Toolkit.scaleX
	 * while measuring, and Screen.addComponent stamps it onto every root
	 * component as it is added. HaxeUIApp's `ready` callback is the one moment
	 * that is both.
	 */
	public static function apply():Float {
		previewDevice();
		var w = 0.0, h = 0.0;
		try {
			var win = hxd.Window.getInstance();
			if (win != null) {
				w = win.width;
				h = win.height;
			}
		} catch (_:Dynamic) {}
		// No window, no scale — leave the toolkit exactly as it shipped rather
		// than guessing a factor from nothing.
		if (w <= 0 || h <= 0) return factor;

		var f = h / BASE_H;
		// Keep MIN_W design units of width: a landscape or tablet-wide screen
		// would otherwise scale by its height and leave the D-pad no room.
		if (w / f < MIN_W) f = w / MIN_W;
		if (f < MIN) f = MIN;
		if (f > MAX) f = MAX;
		f = avoidBadScale(f);

		factor = f;
		// roundScale would fround(2.65) to 3 and overflow the screen it was
		// just measured from; the setters turn autoScale off themselves.
		Toolkit.roundScale = false;
		Toolkit.scaleX = f;
		Toolkit.scaleY = f;
		// On Android this is the one line of logcat that says what the device
		// gave us, which is the only way to tell a scaling fault from a layout
		// one without a debugger attached.
		trace('scale: ${Std.int(w)}x${Std.int(h)} -> ${Math.round(f * 100) / 100}'
			+ ' (${Math.round(w / f)}x${Math.round(h / f)} layout units)');
		return f;
	}

	/**
	 * Exactly 2 is the one scale measured (in JoeClash's Joeditor, on the same
	 * patched haxeui-heaps) not to open a dropdown's list at all — every
	 * neighbouring factor is fine, and the cause was never found. This screen
	 * has a dropdown (the found-TVs list), so a factor that lands on 2 is
	 * nudged off it. 1% is invisible and a device would have to be exactly
	 * 1560 pixels tall to meet it.
	 */
	static inline var BAD = 2.0;

	static function avoidBadScale(f:Float):Float {
		return (Math.abs(f - BAD) < 0.01) ? BAD * 1.01 : f;
	}

	/**
	 * `--device=1080x2400` on the desktop build: reshape the window to that
	 * phone's aspect so the exe shows what the phone will show. The window is
	 * shrunk to fit the monitor — the SCALE then falls out of apply() from the
	 * window it actually got, so the preview is the phone's proportions at a
	 * lower resolution, which is the part worth looking at. The trace at the
	 * end of apply() prints the layout units it settled on: those are what the
	 * phone will get too, whatever resolution the preview ran at.
	 *
	 * ON A DPI-SCALED DESKTOP the window comes out bigger than the fit asked
	 * for — `resize` is taking scaled units while the size read back is real
	 * pixels, so a 150% desktop multiplies the request by 1.5 and the window
	 * can run off the bottom of the monitor. The PROPORTIONS are unaffected,
	 * which is what this is for; ask for a smaller device (the aspect is what
	 * matters, `--device=672x1496` previews the same phone) if it does not fit.
	 *
	 * Never on Android: there the window is already the physical screen, and
	 * resizing it makes the GL viewport a fraction of it.
	 */
	static function previewDevice():Void {
		#if sys
		if (Sys.systemName() == "Android") return;
		var dev = null;
		for (a in Sys.args())
			if (StringTools.startsWith(a, "--device=")) dev = a.substr(9);
		if (dev == null) return;
		var wh = dev.split("x");
		if (wh.length != 2) return;
		var dw = Std.parseInt(wh[0]), dh = Std.parseInt(wh[1]);
		if (dw == null || dh == null || dw <= 0 || dh <= 0) return;

		var w = dw + 0.0, h = dh + 0.0;
		#if hlsdl
		try {
			// Leave the taskbar and title bar their room, and keep the aspect:
			// a window squashed to fit would preview the wrong proportions.
			var sw = sdl.Sdl.getScreenWidth(), sh = sdl.Sdl.getScreenHeight();
			var fit = 1.0;
			if (sw > 0 && w > sw * 0.95) fit = Math.min(fit, sw * 0.95 / w);
			if (sh > 0 && h > sh * 0.90) fit = Math.min(fit, sh * 0.90 / h);
			w *= fit;
			h *= fit;
		} catch (_:Dynamic) {}
		#end
		try hxd.Window.getInstance().resize(Std.int(w), Std.int(h)) catch (_:Dynamic) {}
		#end
	}
}
