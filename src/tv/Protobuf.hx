package tv;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import haxe.io.Input;
import haxe.io.Output;

/**
 * Minimal protobuf (proto3) encoder for the small message subset used by the
 * Android TV Remote protocol v2. Only wire types 0 (varint) and 2
 * (length-delimited) are produced; that is all the protocol uses.
 */
class ProtoWriter {
	var buf:BytesBuffer;

	public function new() {
		buf = new BytesBuffer();
	}

	public function writeVarint(v:Int):Void {
		var n = v;
		while (true) {
			var b = n & 0x7F;
			n >>>= 7;
			if (n != 0) {
				buf.addByte(b | 0x80);
			} else {
				buf.addByte(b);
				break;
			}
		}
	}

	inline function tag(field:Int, wire:Int):Void {
		writeVarint((field << 3) | wire);
	}

	/** varint field (int32/uint32/enum/bool) */
	public function int32(field:Int, v:Int):Void {
		tag(field, 0);
		writeVarint(v);
	}

	/** length-delimited bytes field */
	public function bytes(field:Int, b:Bytes):Void {
		tag(field, 2);
		writeVarint(b.length);
		buf.add(b);
	}

	/** string field */
	public function str(field:Int, s:String):Void {
		bytes(field, Bytes.ofString(s));
	}

	/** embedded message field */
	public function msg(field:Int, w:ProtoWriter):Void {
		bytes(field, w.toBytes());
	}

	public function toBytes():Bytes {
		return buf.getBytes();
	}
}

/**
 * Minimal protobuf decoder. Walk fields with readTag() and skip() what you
 * don't care about.
 */
class ProtoReader {
	var b:Bytes;
	var pos:Int;

	public var eof(get, never):Bool;

	inline function get_eof():Bool {
		return pos >= b.length;
	}

	public function new(b:Bytes) {
		this.b = b;
		this.pos = 0;
	}

	public function readVarint():Int {
		var result = 0;
		var shift = 0;
		while (true) {
			var byte = b.get(pos++);
			result |= (byte & 0x7F) << shift;
			if ((byte & 0x80) == 0) break;
			shift += 7;
		}
		return result;
	}

	public function readTag():{field:Int, wire:Int} {
		var t = readVarint();
		return {field: t >> 3, wire: t & 7};
	}

	public function readBytes():Bytes {
		var len = readVarint();
		var r = b.sub(pos, len);
		pos += len;
		return r;
	}

	public function readString():String {
		return readBytes().toString();
	}

	public function skip(wire:Int):Void {
		switch (wire) {
			case 0: readVarint();
			case 1: pos += 8;
			case 2: pos += readVarint();
			case 5: pos += 4;
			default: throw "Unsupported protobuf wire type: " + wire;
		}
	}
}

/**
 * Framing used on both TV ports (6466/6467): each protobuf message is
 * prefixed with its length as a varint.
 */
class ProtoIO {
	/**
	 * One write per frame, length and payload together. Over TLS every write
	 * is a record of its own: writing the varint a byte at a time sent each
	 * byte in its own encrypted record, which the TV put up with but nothing
	 * else needs to.
	 */
	public static function writeFramed(out:Output, payload:Bytes):Void {
		var frame = new BytesBuffer();
		var n = payload.length;
		while (true) {
			var b = n & 0x7F;
			n >>>= 7;
			if (n != 0) {
				frame.addByte(b | 0x80);
			} else {
				frame.addByte(b);
				break;
			}
		}
		frame.add(payload);
		out.write(frame.getBytes());
		out.flush();
	}

	public static function readFramed(inp:Input):Bytes {
		var len = 0;
		var shift = 0;
		while (true) {
			var byte = inp.readByte();
			len |= (byte & 0x7F) << shift;
			if ((byte & 0x80) == 0) break;
			shift += 7;
		}
		if (len == 0) return Bytes.alloc(0);
		return inp.read(len);
	}
}
