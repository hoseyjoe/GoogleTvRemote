import haxe.ui.Toolkit;
import haxe.ui.core.Application;

/**
 * The remote on haxeui3, on its Heaps backend.
 *
 * What this file used to arrange by hand is the backend's now: on a phone it
 * zooms the scene so the window is 360 units wide, raises the soft keyboard
 * for a focused text field and moves the UI clear of it, and draws text in its
 * own distance-field faces, which stay sharp under that zoom.
 */
class Main {
	public static function main() {
		Toolkit.theme = "default-dark";
		var app = new Application();
		app.onReady = function() {
			app.mainWindow.addComponent(new ui.MainView());
		};
		app.start();
	}
}
