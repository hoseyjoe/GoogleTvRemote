package tv;

import haxe.io.Bytes;

/**
 * The UDP Discovery needs, on whichever socket the target has: HashLink's
 * `sys.net.UdpSocket`, or on the JVM (which has none in Haxe's library)
 * Java's own `DatagramSocket`.
 */
class Udp {
	#if jvm
	var s:java.net.DatagramSocket;
	#else
	var s:sys.net.UdpSocket;
	#end

	/** A socket on any free local port. */
	public function new() {
		#if jvm
		s = new java.net.DatagramSocket(0);
		#else
		s = new sys.net.UdpSocket();
		s.bind(new sys.net.Host("0.0.0.0"), 0);
		#end
	}

	public function setTimeout(sec:Float):Void {
		#if jvm
		s.setSoTimeout(Std.int(sec * 1000));
		#else
		s.setTimeout(sec);
		#end
	}

	/** Fire and forget; a failure (no route, say) is ignored. */
	public function sendTo(data:Bytes, ip:String, port:Int):Void {
		try {
			#if jvm
			s.send(new java.net.DatagramPacket(data.getData(), 0, data.length, java.net.InetAddress.getByName(ip), port));
			#else
			var a = new sys.net.Address();
			a.host = new sys.net.Host(ip).ip;
			a.port = port;
			s.sendTo(data, 0, data.length, a);
			#end
		} catch (_:Dynamic) {}
	}

	/** One datagram into `buf`: its length and who sent it. Length 0 when the
	    timeout passed with nothing. */
	public function receive(buf:Bytes):{len:Int, ip:String} {
		return try {
			#if jvm
			var p = new java.net.DatagramPacket(buf.getData(), 0, buf.length);
			s.receive(p);
			{len: p.getLength(), ip: p.getAddress().getHostAddress()};
			#else
			var from = new sys.net.Address();
			var n = s.readFrom(buf, 0, buf.length, from);
			{len: n, ip: ipToString(from.host)};
			#end
		} catch (_:Dynamic) {len: 0, ip: null};
	}

	public function close():Void {
		try s.close() catch (_:Dynamic) {}
	}

	/**
	 * Our own address on the route to `dest`, or null if there is none.
	 * Connecting a datagram socket sends nothing: it is the kernel's route
	 * lookup, and the socket's local address names the interface that won.
	 */
	public static function localAddressToward(dest:String):Null<String> {
		#if jvm
		var d:java.net.DatagramSocket = null;
		return try {
			d = new java.net.DatagramSocket();
			d.connect(java.net.InetAddress.getByName(dest), 5353);
			var ip = d.getLocalAddress().getHostAddress();
			d.close();
			ip;
		} catch (_:Dynamic) {
			if (d != null) try d.close() catch (_:Dynamic) {}
			null;
		}
		#else
		var u:sys.net.UdpSocket = null;
		return try {
			u = new sys.net.UdpSocket();
			u.connect(new sys.net.Host(dest), 5353);
			var ip = u.host().host.toString();
			u.close();
			ip;
		} catch (_:Dynamic) {
			if (u != null) try u.close() catch (_:Dynamic) {}
			null;
		}
		#end
	}

	#if !jvm
	static function ipToString(ip:Int):String {
		return (ip & 0xFF) + "." + ((ip >> 8) & 0xFF) + "." + ((ip >> 16) & 0xFF) + "." + ((ip >>> 24) & 0xFF);
	}
	#end
}
