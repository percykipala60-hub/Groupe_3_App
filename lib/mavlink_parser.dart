import 'dart:typed_data';

/// A simplified MAVLink telemetry packet parser that extracts Attitude,
/// GlobalPositionInt, and VFR_HUD messages from raw biary streams.
class MavlinkParser {
  final List<int> _buffer = [];

  // MAVLink Magic bytes
  static const int START_V1 = 0xFE;
  static const int START_V2 = 0xFD;

  // Message IDs
  static const int MSG_ID_ATTITUDE = 30;
  static const int MSG_ID_GLOBAL_POSITION_INT = 33;
  static const int MSG_ID_VFR_HUD = 74;

  /// Feed raw bytes into the parser. Returns a list of parsed JSON-like map objects.
  List<Map<String, dynamic>> parseBytes(Uint8List data) {
    _buffer.addAll(data);
    List<Map<String, dynamic>> messages = [];

    while (_buffer.isNotEmpty) {
      // Find start byte
      int startIndex =
          _buffer.indexWhere((b) => b == START_V1 || b == START_V2);

      if (startIndex == -1) {
        // No start byte found, clear buffer
        _buffer.clear();
        break;
      }

      // Drop garbage bytes before start
      if (startIndex > 0) {
        _buffer.removeRange(0, startIndex);
      }

      if (_buffer.isEmpty) break;

      int magic = _buffer[0];
      bool isV2 = magic == START_V2;

      // Check if we have enough bytes for header
      int headerLen = isV2 ? 10 : 6;
      if (_buffer.length < headerLen) break; // Wait for more data

      int payloadLen = _buffer[1];
      int incompatFlags = isV2 ? _buffer[2] : 0;
      bool hasSignature = isV2 && (incompatFlags & 0x01) != 0;

      int packetLen = headerLen + payloadLen + 2 + (hasSignature ? 13 : 0);

      // Check if we have the full packet
      if (_buffer.length < packetLen) break; // Wait for more data

      // Extract msgId
      int msgId = 0;
      if (isV2) {
        msgId = _buffer[7] | (_buffer[8] << 8) | (_buffer[9] << 16);
      } else {
        msgId = _buffer[5];
      }

      // We have a full packet, let's extract payload
      Uint8List payload = Uint8List.fromList(
          _buffer.sublist(headerLen, headerLen + payloadLen));

      // Remove the processed packet from buffer
      _buffer.removeRange(0, packetLen);

      // Parse specific messages
      try {
        final parsed = _parseMessage(msgId, payload);
        if (parsed != null) {
          messages.add(parsed);
        }
      } catch (e) {
        print("Mavlink parse error for msg $msgId: $e");
      }
    }

    return messages;
  }

  Map<String, dynamic>? _parseMessage(int msgId, Uint8List payload) {
    var byteData = ByteData.sublistView(payload);

    if (msgId == MSG_ID_GLOBAL_POSITION_INT && payload.length >= 28) {
      // uint32 time_boot_ms, int32 lat, int32 lon, int32 alt, int32 relative_alt, int16 vx, int16 vy, int16 vz, uint16 hdg
      int lat = byteData.getInt32(4, Endian.little);
      int lon = byteData.getInt32(8, Endian.little);
      int alt = byteData.getInt32(12, Endian.little);
      int vz = byteData.getInt16(24, Endian.little);

      return {
        "type": "GLOBAL_POSITION_INT",
        "latitude": lat / 1e7,
        "longitude": lon / 1e7,
        "altitude": alt / 1000.0,
        "vz": vz / 100.0,
      };
    } else if (msgId == MSG_ID_ATTITUDE && payload.length >= 28) {
      // uint32 time_boot_ms, float roll, float pitch, float yaw, float rollspeed, float pitchspeed, float yawspeed
      double roll = byteData.getFloat32(4, Endian.little);
      double pitch = byteData.getFloat32(8, Endian.little);
      double yaw = byteData.getFloat32(12, Endian.little);

      return {
        "type": "ATTITUDE",
        "roll": roll * 57.3,
        "pitch": pitch * 57.3,
        "yaw": yaw * 57.3,
      };
    } else if (msgId == MSG_ID_VFR_HUD && payload.length >= 20) {
      // float airspeed, float groundspeed, int16 heading, uint16 throttle, float alt, float climb
      double groundspeed = byteData.getFloat32(4, Endian.little);

      return {
        "type": "VFR_HUD",
        "vx": groundspeed,
        "vy": 0.0,
      };
    }

    return null;
  }
}
