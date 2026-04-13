import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
// ignore: uri_does_not_exist
import 'dart:js_util' as js_util;
// ignore: uri_does_not_exist
import 'dart:html' as html;
import 'mavlink_parser.dart';
import 'usb_port_info.dart';

class UsbService {
  static final UsbService _instance = UsbService._internal();
  factory UsbService() => _instance;
  UsbService._internal();

  final MavlinkParser _parser = MavlinkParser();

  final StreamController<Map<String, dynamic>> _dataStreamController =
      StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get dataStream => _dataStreamController.stream;

  bool get isConnected => _isConnected;
  bool _isConnected = false;
  Timer? _simulatorTimer;
  dynamic _webPort;
  dynamic _webReader;

  Future<List<UsbPortInfo>> getPorts() async {
    return [];
  }

  Future<bool> connect(String portId) async {
    disconnect();
    _isConnected = true;
    if (portId == 'SIMULATION') {
      _startSimulator();
      return true;
    }
    return false;
  }

  Future<bool> connectWeb() async {
    try {
      final nav = html.window.navigator;
      if (!js_util.hasProperty(nav, 'serial')) {
        return false;
      }
      final serial = js_util.getProperty(nav, 'serial');
      final portPromise = js_util.callMethod(serial, 'requestPort', []);
      _webPort = await js_util.promiseToFuture(portPromise);
      final openPromise = js_util.callMethod(_webPort, 'open', [
        js_util.jsify({'baudRate': 57600})
      ]);
      await js_util.promiseToFuture(openPromise);
      _isConnected = true;
      _readWebPort();
      return true;
    } catch (e) {
      return false;
    }
  }

  void _readWebPort() async {
    try {
      final readable = js_util.getProperty(_webPort, 'readable');
      _webReader = js_util.callMethod(readable, 'getReader', []);
      while (_isConnected) {
        final readPromise = js_util.callMethod(_webReader, 'read', []);
        final result = await js_util.promiseToFuture(readPromise);
        final done = js_util.getProperty(result, 'done');
        if (done == true) break;
        final value = js_util.getProperty(result, 'value');
        if (value != null) {
          Uint8List bytes = Uint8List.view((value as dynamic).buffer);
          _processBytes(bytes);
        }
      }
    } catch (e) {
      // Catching errors
    }
    disconnect();
  }

  void _processBytes(Uint8List data) {
    try {
      List<Map<String, dynamic>> messages = _parser.parseBytes(data);
      for (var msg in messages) {
        msg['timestamp'] = DateTime.now().toUtc().toIso8601String();
        _dataStreamController.add(msg);
      }
    } catch (e) {
      // Catching parser errors
    }
  }

  void _startSimulator() {
    double alt = 0.0;
    double vz = 0.0;
    double vx = 0.0;
    double vy = 0.0;
    double roll = 0.0;
    double pitch = 0.0;
    double yaw = 0.0;
    double lat = 48.8566;
    double lon = 2.3522;
    final random = Random();
    int ticks = 0;
    _simulatorTimer = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      ticks++;
      vz = (vz + (random.nextDouble() * 4 - 2)).clamp(-20.0, 20.0);
      vx = (vx + (random.nextDouble() * 3 - 1.5)).clamp(-15.0, 15.0);
      vy = (vy + (random.nextDouble() * 3 - 1.5)).clamp(-15.0, 15.0);
      alt = (alt + vz).clamp(0.0, 120.0);
      if (alt <= 0) {
        vz = vz.clamp(0, 20);
        vx *= 0.8;
        vy *= 0.8;
      }
      roll = (roll + (random.nextDouble() * 10 - 5)).clamp(-45.0, 45.0);
      pitch = (pitch + (random.nextDouble() * 10 - 5)).clamp(-45.0, 45.0);
      yaw = (yaw + (random.nextDouble() * 20 - 10)) % 360;
      double dt = 0.25;
      lat += (vx * dt) / 111320.0;
      lon += (vy * dt) / (111320.0 * cos(lat * pi / 180.0));
      bool isBlackout = ticks >= 40 && ticks <= 60;
      Map<String, dynamic> combinedState = {
        "timestamp": DateTime.now().toUtc().toIso8601String(),
        "altitude": isBlackout ? null : alt,
        "vz": isBlackout ? null : vz,
        "vx": isBlackout ? null : vx,
        "vy": isBlackout ? null : vy,
        "roll": isBlackout ? null : roll,
        "pitch": isBlackout ? null : pitch,
        "yaw": isBlackout ? null : yaw,
        "temperature": 25.0 + (random.nextDouble() - 0.5),
        "latitude": isBlackout ? null : lat,
        "longitude": isBlackout ? null : lon,
      };
      _dataStreamController.add(combinedState);
    });
  }

  void disconnect() {
    _isConnected = false;
    _simulatorTimer?.cancel();
    _simulatorTimer = null;
    _closeWebPort();
  }

  void _closeWebPort() async {
    try {
      if (_webReader != null) {
        js_util.callMethod(_webReader, 'cancel', []);
        js_util.callMethod(_webReader, 'releaseLock', []);
        _webReader = null;
      }
      if (_webPort != null) {
        final closePromise = js_util.callMethod(_webPort, 'close', []);
        await js_util.promiseToFuture(closePromise);
        _webPort = null;
      }
    } catch (e) {
      // silent fail
    }
  }
}
