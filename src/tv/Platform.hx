package tv;

/**
 * What differs when the app is on Android, in one place for both Android
 * builds: heaps-android (HashLink) and android-widgets (the JVM).
 */
class Platform {
	/**
	 * Runtime on HashLink — heaps-android deliberately does NOT define
	 * `android` (it collides with haxeui-core's native-widget path), so only
	 * the running system can say. On the JVM, `Sys.systemName()` answers from
	 * `os.name`, which on a phone is "Linux"; the build says it instead.
	 */
	public static inline function isAndroid():Bool {
		#if haxeui_android
		return true;
		#else
		return Sys.systemName() == "Android";
		#end
	}

	/**
	 * A folder of this app's own that it may write: where certs/ and
	 * settings.json go on a phone, whose working directory is read-only.
	 * Null off Android (the working directory is used there).
	 */
	public static function dataDir():Null<String> {
		if (!isAndroid()) return null;
		#if haxeui_android
		var activity = haxe.ui.backend.android.HaxeUIActivity.current;
		return activity == null ? null : activity.getFilesDir().getAbsolutePath();
		#else
		var home = Sys.getEnv("HOME");
		return (home == null || home == "") ? null : home;
		#end
	}

	/**
	 * Hold Wi-Fi multicast open while `body` runs. Android's Wi-Fi drops
	 * multicast it was not asked to keep, which is what mDNS replies sent to
	 * the group are. Only the android-widgets build can ask (heaps-android
	 * reaches no Java), so elsewhere this just runs `body`.
	 */
	public static function withMulticast(body:Void->Void):Void {
		#if haxeui_android
		var lock:android.net.wifi.WifiManager.WifiManager_MulticastLock = null;
		try {
			var activity = haxe.ui.backend.android.HaxeUIActivity.current;
			var wifi:android.net.wifi.WifiManager = cast activity.getApplicationContext()
				.getSystemService(android.content.Context.WIFI_SERVICE);
			lock = wifi.createMulticastLock("tv-discovery");
			lock.setReferenceCounted(false);
			lock.acquire();
		} catch (_:Dynamic) {
			lock = null; // discovery still runs, on unicast replies alone
		}
		try {
			body();
		} catch (e:Dynamic) {
			if (lock != null) try lock.release() catch (_:Dynamic) {}
			throw e;
		}
		if (lock != null) try lock.release() catch (_:Dynamic) {}
		#else
		body();
		#end
	}
}
