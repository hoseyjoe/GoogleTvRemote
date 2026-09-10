import haxe.ui.Toolkit;
import haxe.ui.backend.heaps.SDFFonts;

/** Installs the SDF atlas used by the UI so text stays sharp at device scale. */
class UiFont {
	static inline var ID = "GameFont.fnt";
	static inline var SIZE = 16;

	public static function install():Void {
		try {
			hxd.Res.loader.loadCache(ID, hxd.res.BitmapFont)
				.toSdfFont(SIZE, h2d.Font.SDFChannel.Alpha, 0.5, -1);
			SDFFonts.register(ID, h2d.Font.SDFChannel.Alpha, 0.5, -1);
			Toolkit.styleSheet.parse('.component { font-name: "$ID"; }');
		} catch (e:Dynamic) {
			trace("SDF UI font unavailable: " + Std.string(e));
		}
	}
}
