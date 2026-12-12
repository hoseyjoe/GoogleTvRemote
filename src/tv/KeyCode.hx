package tv;

/** Android KeyEvent codes used by RemoteKeyInject (subset). */
class KeyCode {
	public static inline var HOME = 3;
	public static inline var BACK = 4;
	public static inline var DPAD_UP = 19;
	public static inline var DPAD_DOWN = 20;
	public static inline var DPAD_LEFT = 21;
	public static inline var DPAD_RIGHT = 22;
	public static inline var DPAD_CENTER = 23;
	public static inline var VOLUME_UP = 24;
	public static inline var VOLUME_DOWN = 25;
	public static inline var POWER = 26;
	public static inline var MENU = 82;
	public static inline var SEARCH = 84;
	public static inline var MEDIA_PLAY_PAUSE = 85;
	public static inline var MEDIA_NEXT = 87;
	public static inline var MEDIA_PREVIOUS = 88;
	public static inline var MEDIA_REWIND = 89;
	public static inline var MEDIA_FAST_FORWARD = 90;
	public static inline var VOLUME_MUTE = 164;
	public static inline var INFO = 165;
	public static inline var CHANNEL_UP = 166;
	public static inline var CHANNEL_DOWN = 167;
	/** The remote's "TV" key: switches to live TV. */
	public static inline var TV = 170;
	public static inline var GUIDE = 172;
	public static inline var CAPTIONS = 175;
	public static inline var SETTINGS = 176;
	public static inline var TV_INPUT = 178;
	public static inline var ASSIST = 219;
}

/** RemoteDirection values for key injection. */
class KeyDirection {
	public static inline var START_LONG = 1;
	public static inline var END_LONG = 2;
	public static inline var SHORT = 3;
}
