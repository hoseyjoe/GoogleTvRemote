package tv;

import sys.thread.Deque;

/** Events pushed from background protocol threads to the UI thread. */
enum TvEvent {
	PairingCodeNeeded;
	Paired;
	PairingFailed(reason:String);
	Connected;
	Disconnected(reason:String);
	Volume(level:Int, max:Int, muted:Bool);
	TvFound(name:String, ip:String);
	ScanFinished;
	Log(message:String);
}

/**
 * Thread-safe event queue. Protocol threads push(); the UI polls from a
 * HaxeUI timer on the main thread.
 */
class EventBus {
	static var queue = new Deque<TvEvent>();

	public static function push(e:TvEvent):Void {
		queue.add(e);
	}

	public static function poll():Null<TvEvent> {
		return queue.pop(false);
	}
}
