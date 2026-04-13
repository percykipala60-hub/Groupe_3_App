import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'dart:math';
import 'dart:convert';

import 'package:flutter_libserialport/flutter_libserialport.dart';
import 'package:usb_serial/usb_serial.dart';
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

  bool _isConnected = false;
  bool get isConnected => _isConnected;

  SerialPort? _windowsPort;
  UsbPort? _androidPort;
  StreamSubscription? _serialSubscription;
  Timer? _simulatorTimer;

  Future<List<UsbPortInfo>> getPorts() async {
    List<UsbPortInfo> ports = [];

    try {
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        // Safe Serial enumeration
        try {
          for (final name in SerialPort.availablePorts) {
            final port = SerialPort(name);
            String desc = port.description ?? 'Port Série';
            ports.add(UsbPortInfo(
                id: name,
                name: '📻 $name - $desc',
                isConnectable: true,
                type: 'serial'));
            port.dispose();
          }
        } catch (e) {
          print("Erreur listage SerialPort: $e");
        }

        // Expanded view for Windows with Timeout
        if (Platform.isWindows) {
          try {
            var result = await Process.run('powershell', [
              '-NoProfile',
              '-NonInteractive',
              '-Command',
              '[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; Get-CimInstance Win32_PnPEntity | Where-Object { \$_.PNPDeviceID -like "USB*" -or \$_.PNPClass -in "WPD", "Image" } | Select-Object Name, PNPDeviceID | ConvertTo-Json'
            ]).timeout(const Duration(seconds: 3));

            if (result.exitCode == 0) {
              String output = result.stdout.toString().trim();
              if (output.isNotEmpty) {
                var jsonList = jsonDecode(output);
                if (jsonList is! List) jsonList = [jsonList];
                print(
                    "Scanner CIM: \${jsonList.length} périphériques détectés.");
                for (var item in jsonList) {
                  String name = item['Name']?.toString() ?? 'Périphérique USB';
                  String id = item['PNPDeviceID']?.toString() ?? 'Unknown';

                  String type = 'generic';
                  String lowerName = name.toLowerCase();
                  if (lowerName.contains('phone') ||
                      lowerName.contains('mobile') ||
                      lowerName.contains('samsung') ||
                      lowerName.contains('apple') ||
                      lowerName.contains('iphone')) {
                    type = 'phone';
                  } else if (lowerName.contains('mass storage') ||
                      lowerName.contains('stockage') ||
                      lowerName.contains('flash') ||
                      lowerName.contains('usb drive')) {
                    type = 'storage';
                  }

                  if (!lowerName.contains('hub racine') &&
                      !lowerName.contains('root hub') &&
                      !lowerName.contains('contrôleur') &&
                      !lowerName.contains('controller')) {
                    ports.add(UsbPortInfo(
                      id: id,
                      name: name,
                      isConnectable: false,
                      type: type,
                    ));
                  }
                }
              }
            }
          } catch (e) {
            print("Le scan PowerShell a expiré ou a échoué: $e");
            // We continue with just the serial ports if it fails
          }
        }
      } else if (Platform.isAndroid) {
        List<UsbDevice> devices = await UsbSerial.listDevices();
        for (var device in devices) {
          ports.add(UsbPortInfo(
              id: device.deviceId.toString(),
              name:
                  '📻 USB ${device.deviceName} (${device.productName ?? "Périphérique"})',
              isConnectable: true,
              type: 'serial'));
        }
      }
    } catch (e) {
      print("Erreur listage ports: $e");
    }

    return ports;
  }

  Future<bool> connect(String portId) async {
    disconnect();
    _isConnected = true;

    if (portId == 'SIMULATION') {
      _startSimulator();
      return true;
    }

    try {
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        _windowsPort = SerialPort(portId);
        if (!_windowsPort!.openReadWrite()) {
          print(SerialPort.lastError);
          return false;
        }

        SerialPortConfig config = SerialPortConfig()
          ..baudRate = 57600
          ..bits = 8
          ..stopBits = 1
          ..parity = SerialPortParity.none;
        _windowsPort!.config = config;

        _readWindowsPort();
        return true;
      } else if (Platform.isAndroid) {
        List<UsbDevice> devices = await UsbSerial.listDevices();
        UsbDevice? targetDevice;
        for (var d in devices) {
          if (d.deviceId.toString() == portId) {
            targetDevice = d;
            break;
          }
        }

        if (targetDevice == null) return false;

        _androidPort = await targetDevice.create();
        bool opened = await _androidPort!.open();
        if (!opened) return false;

        await _androidPort!.setDTR(true);
        await _androidPort!.setRTS(true);
        await _androidPort!.setPortParameters(
            57600, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);

        _serialSubscription =
            _androidPort!.inputStream!.listen((Uint8List data) {
          _processBytes(data);
        });

        return true;
      }
    } catch (e) {
      print("Erreur connexion port: $e");
      disconnect();
      return false;
    }
    return false;
  }

  /// Only used on Web
  Future<bool> connectWeb() async => false;

  void _processBytes(Uint8List data) {
    try {
      List<Map<String, dynamic>> messages = _parser.parseBytes(data);
      for (var msg in messages) {
        msg['timestamp'] = DateTime.now().toUtc().toIso8601String();
        // Since the parser extracts different parts, we merge them into a state payload
        // that's compatible with the previous python script structure.
        _dataStreamController.add(msg);
      }
    } catch (e) {
      print("Parse error: $e");
    }
  }

  void _readWindowsPort() async {
    final reader = SerialPortReader(_windowsPort!);
    _serialSubscription = reader.stream.listen((data) {
      _processBytes(data);
    }, onError: (error) {
      print("Erreur lecture série: $error");
      disconnect();
    });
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

    _simulatorTimer =
        Timer.periodic(const Duration(milliseconds: 250), (timer) {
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

      bool isBlackout = ticks >= 40 && ticks <= 60; // 10 to 15 seconds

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
    _serialSubscription?.cancel();
    _serialSubscription = null;

    try {
      if (_windowsPort != null) {
        if (_windowsPort!.isOpen) _windowsPort!.close();
        _windowsPort!.dispose();
        _windowsPort = null;
      }
    } catch (_) {}

    try {
      if (_androidPort != null) {
        _androidPort!.close();
        _androidPort = null;
      }
    } catch (_) {}
  }
}
