package tv;

import haxe.Json;
import sys.FileSystem;
import sys.io.File;

typedef SavedTv = {name:String, ip:String};

typedef SettingsData = {tvs:Array<SavedTv>, lastIp:Null<String>};

/**
 * Tiny persistent store (settings.json in the working directory, next to
 * certs/): remembers every TV that was successfully paired or connected,
 * and which one was used last.
 */
class Settings {
	static inline var FILE = "settings.json";

	/**
	 * Where the file actually lives. On Android the working directory is not
	 * writable — the same thing that sent CertStore looking for $HOME — so a
	 * plain relative path silently never saved, and the app forgot every TV it
	 * had ever paired with. That also left discovery with no hint addresses to
	 * probe, which is half of why a scan there finds nothing.
	 */
	static var path(get, never):String;
	static var _path:String = null;

	static function get_path():String {
		if (_path != null) return _path;
		_path = FILE;
		if (CertStore.isAndroid()) {
			var home = Sys.getEnv("HOME");
			if (home != null && home != "") _path = home + "/" + FILE;
		}
		return _path;
	}

	public static function load():SettingsData {
		if (!FileSystem.exists(path)) return {tvs: [], lastIp: null};
		return try {
			var d:SettingsData = Json.parse(File.getContent(path));
			if (d.tvs == null) d.tvs = [];
			d;
		} catch (_:Dynamic) ({tvs: [], lastIp: null});
	}

	/** Upsert a TV and mark it as the most recently used. */
	public static function remember(name:String, ip:String):Void {
		if (ip == null || ip == "") return;
		var d = load();
		var found = false;
		for (tv in d.tvs) {
			if (tv.ip == ip) {
				found = true;
				// keep the best name we have; scans give real names,
				// manual connections just say "Android TV"
				if (name != null && name != "" && name != "Android TV" && name != "Google TV")
					tv.name = name;
			}
		}
		if (!found) d.tvs.push({name: (name == null || name == "") ? "Android TV" : name, ip: ip});
		d.lastIp = ip;
		try File.saveContent(path, Json.stringify(d, null, "  ")) catch (_:Dynamic) {}
	}
}
