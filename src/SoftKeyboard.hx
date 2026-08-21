import haxe.ui.components.TextField;
import haxe.ui.events.FocusEvent;
import haxe.ui.events.MouseEvent;

/**
 * The Android on-screen keyboard, raised when a text field takes focus.
 *
 * Android shows no keyboard on its own. SDL puts one up only when asked —
 * `SDL_StartTextInput` — and nothing in this stack was ever asking, so tapping
 * a field focused it, drew a caret in it, and left you with no way to type into
 * it. That is the whole fault: not a missing feature anywhere below, just a
 * call no layer had a reason to make.
 *
 * EVERYTHING ELSE WAS ALREADY THERE, which is why this is as small as it is.
 * hlsdl exports the entry point (`text_input` in sdl.c, and it is present in
 * heaps-android's prebuilt libhlsdl.so — checked, unlike the four symbols that
 * forced --dce full). heaps already turns SDL's text events into
 * `hxd.Event.ETextInput`, and haxeui-heaps builds its fields on `h2d.TextInput`
 * which consumes them. So the characters have a path the moment the keyboard
 * exists. What was missing was a Haxe binding to that entry point and someone
 * to call it.
 *
 * ANDROID ONLY, on purpose. On desktop the keyboard is the one on the desk and
 * SDL already has text events running; calling this there would be a no-op at
 * best and is not worth the risk of changing something that works.
 */
class SoftKeyboard {
	#if hlsdl
	/**
	 * `sdl_text_input` — starts or stops text input on every open window.
	 * Declared here rather than in the hlsdl checkout so the binding travels
	 * with the app that needs it, and `?` so a build whose sdl library
	 * predates the symbol still loads (the call is guarded below).
	 */
	@:hlNative("?sdl", "text_input")
	static function sdlTextInput(enable:Bool):Void {}
	#end

	/** Raise (or drop) the keyboard. Answers whether the request went out. */
	public static function set(visible:Bool):Bool {
		if (!tv.CertStore.isAndroid()) return false;
		#if hlsdl
		return try {
			sdlTextInput(visible);
			true;
		} catch (_:Dynamic) false;
		#else
		return false;
		#end
	}

	/**
	 * Wire a field so tapping it shows the keyboard and leaving it hides the
	 * keyboard again. Safe to call on every platform — it does nothing
	 * anywhere the keyboard is not the phone's.
	 *
	 * ON THE TAP, NOT ON THE FOCUS, and the difference is visible: HaxeUI
	 * focuses the first field by itself as soon as the screen is up, so a
	 * keyboard tied to focus opens over the app before it has been touched
	 * (which is what the app used to do, and why its first screenshot was
	 * mostly keyboard). A tap is the user asking to type; nothing else is.
	 */
	public static function attach(field:TextField):Void {
		if (field == null || !tv.CertStore.isAndroid()) return;
		field.registerEvent(MouseEvent.CLICK, _ -> set(true));
		field.registerEvent(FocusEvent.FOCUS_OUT, _ -> set(false));
	}
}
