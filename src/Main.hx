import haxe.ui.HaxeUIApp;
import haxe.ui.Toolkit;

class Main {
	public static function main() {
		Toolkit.theme = "dark";
		var app = new HaxeUIApp();
		app.ready(function() {
			UiFont.install();
			// The window exists by now (heaps made it) and nothing has been
			// built yet — both required. See Scale.
			Scale.apply();
			app.addComponent(new ui.MainView());
		});
		app.start();
	}
}
