import 'dart:io';
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screenshot/screenshot.dart';
import 'package:share_plus/share_plus.dart';
import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:universal_html/html.dart' as html;
import 'usb_service.dart';
import 'excel_service.dart';

class GraphWidget extends StatefulWidget {
  const GraphWidget({super.key});

  @override
  GraphWidgetState createState() => GraphWidgetState();
}

class GraphWidgetState extends State<GraphWidget> {
  DatabaseReference? dbRef;
  String _currentMode = 'cloud';
  List<Map<String, dynamic>> dataPoints = [];
  static const int _minUpdateIntervalMs = 100; // Ingest data at 10Hz to match UI refresh
  DateTime? _lastDataIngestedTime;


  List<Map<String, dynamic>> _offlineSyncQueue = [];
  bool _isSyncingOffline = false;

  Future<void> _trySyncOfflineQueue() async {
    if (_isSyncingOffline || _offlineSyncQueue.isEmpty) return;
    _isSyncingOffline = true;
    
    try {
      Map<String, dynamic> bulkData = {};
      final List<Map<String, dynamic>> queueCopy = List.from(_offlineSyncQueue);
      final int batchId = DateTime.now().microsecondsSinceEpoch;
      
      for (int i = 0; i < queueCopy.length; i++) {
        final key = "point_${batchId}_$i";
        bulkData[key] = queueCopy[i];
      }
      
      final response = await http.patch(
        Uri.parse('https://drone-monitoring-g3-default-rtdb.firebaseio.com/flight_data.json'),
        body: json.encode(bulkData)
      ).timeout(const Duration(seconds: 5));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        _offlineSyncQueue.removeWhere((element) => queueCopy.contains(element));
      }
    } catch (_) {
      // Ignore les erreurs de connexion pour laisser la file s'allonger
    } finally {
      _isSyncingOffline = false;
    }
  }

  void setMode(String mode) {
    if (_currentMode == mode) return;
    setState(() {
      _currentMode = mode;
    });
    refreshData();
  }

  StreamSubscription<DatabaseEvent>? _dataSubscription;
  StreamSubscription<String>? _restSubscription;
  StreamSubscription<Map<String, dynamic>>? _usbSubscription;
  Timer? _renderTimer;
  Timer? _expansionTimer;
  int? selectedGraphIndex;
  
  DateTime? _firstDataReceivedTime;
  
  // Pour cacher/afficher la barre latérale et la redimensionner
  bool _showTelemetry = true;
  bool _initializedConfig = false;
  double _customSidebarWidth = 150.0;
  bool _isDragging = false;

  final ScreenshotController screenshotController = ScreenshotController();
  double? _minX;
  double? _maxX;
  double _dataMaxX = 60.0;

  void _startExpansionTimer() {
    _expansionTimer?.cancel();
    _expansionTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_firstDataReceivedTime == null || dataPoints.isEmpty) return;
      final DateTime firstTime = dataPoints.first['timestamp'] as DateTime;
      final DateTime lastTime = dataPoints.last['timestamp'] as DateTime;
      final double dataDuration = lastTime.difference(firstTime).inSeconds.toDouble();
      final double elapsedSinceFirstReceive = DateTime.now().difference(_firstDataReceivedTime!).inSeconds.toDouble();
      
      final double finalMaxX = max(60.0, max(elapsedSinceFirstReceive, dataDuration));
      if (finalMaxX > _dataMaxX) {
        if (mounted) {
          setState(() {
            _dataMaxX = finalMaxX;
          });
        }
      }
    });
  }



  @override
  void initState() {
    super.initState();
    _startExpansionTimer();
    try {
      if (kIsWeb || Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows) {
        dbRef = FirebaseDatabase.instance.ref('flight_data');
      }
      _setupDataStream();
    } catch (e) {
      debugPrint("Erreur init Firebase DB: $e");
    }
  }
  
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initializedConfig) {
      // Configuration initiale selon la taille de l'écran
      if (MediaQuery.of(context).size.width < 500) {
        _showTelemetry = false;
        _customSidebarWidth = 100.0;
      } else {
        _customSidebarWidth = 150.0;
      }
      _initializedConfig = true;
    }
  }

  @override
  void dispose() {
    _dataSubscription?.cancel();
    _restSubscription?.cancel();
    _usbSubscription?.cancel();
    _renderTimer?.cancel();
    _expansionTimer?.cancel();
    super.dispose();
  }

  Future<void> saveFlightData() async {
    _expansionTimer?.cancel();
    if (dataPoints.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Aucune donnée de vol à enregistrer.')),
      );
      return;
    }

    try {
      double maxAltitude = 0;
      double totalSpeed = 0;
      double totalTemp = 0;
      double maxTemp = -100;
      double totalRoll = 0;
      double totalPitch = 0;
      double totalYaw = 0;

      for (var p in dataPoints) {
        double? alt = p['altitude']?.toDouble();
        if (alt != null && alt > maxAltitude) maxAltitude = alt;
        
        double vx = p['vx']?.toDouble() ?? 0.0;
        double vy = p['vy']?.toDouble() ?? 0.0;
        double vz = p['vz']?.toDouble() ?? 0.0;
        double speed = sqrt(vx * vx + vy * vy + vz * vz);
        totalSpeed += speed;
        
        double temp = p['temperature']?.toDouble() ?? 25.0;
        if (temp > maxTemp) maxTemp = temp;
        totalTemp += temp;
        
        totalRoll += p['roll']?.toDouble() ?? 0.0;
        totalPitch += p['pitch']?.toDouble() ?? 0.0;
        totalYaw += p['yaw']?.toDouble() ?? 0.0;
      }

      double avgSpeed = totalSpeed / dataPoints.length;
      double avgTemp = totalTemp / dataPoints.length;
      double avgRoll = totalRoll / dataPoints.length;
      double avgPitch = totalPitch / dataPoints.length;
      double avgYaw = totalYaw / dataPoints.length;
      
      int durationSeconds = dataPoints.last['timestamp'].difference(dataPoints.first['timestamp']).inSeconds;
      double startLat = dataPoints.isNotEmpty ? (dataPoints.first['latitude']?.toDouble() ?? 0.0) : 0.0;
      double startLon = dataPoints.isNotEmpty ? (dataPoints.first['longitude']?.toDouble() ?? 0.0) : 0.0;

      await FirebaseFirestore.instance.collection('flights').add({
        'date': FieldValue.serverTimestamp(),
        'duration': durationSeconds,
        'max_altitude': maxAltitude,
        'avg_speed': avgSpeed,
        'avg_temperature': avgTemp,
        'max_temperature': maxTemp,
        'avg_roll': avgRoll,
        'avg_pitch': avgPitch,
        'avg_yaw': avgYaw,
        'start_latitude': startLat,
        'start_longitude': startLon,
        'data_points_count': dataPoints.length,
        'telemetry': dataPoints.map((p) {
          final map = Map<String, dynamic>.from(p);
          // Convert DateTime to ISO string for Firestore serialization if needed,
          // though Firestore can handle Timestamp, consistency is better.
          if (map['timestamp'] is DateTime) {
            map['timestamp'] = (map['timestamp'] as DateTime).toIso8601String();
          }
          return map;
        }).toList(),
      });

      if (mounted) {
        _offlineSyncQueue.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Vol enregistré avec succès dans Firestore !', style: TextStyle(color: Colors.white)), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      debugPrint("Erreur lors de l'enregistrement du vol: $e");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur lors de l\'enregistrement : $e', style: const TextStyle(color: Colors.white)), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> exportFlightDataToExcel() async {
    if (dataPoints.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Aucune donnée à exporter.', style: TextStyle(color: Colors.white))),
      );
      return;
    }
    try {
      final String timestamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.')[0];
      final fileName = 'Vol_Drone_$timestamp';
      
      // On affiche un message neutre (car l'opération peut prendre quelques secondes)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Préparation de l\'export Excel...', style: TextStyle(color: Colors.white)), duration: Duration(seconds: 1)),
      );
      
      await ExcelService().exportToExcel(dataPoints, fileName);
      
    } catch (e) {
      debugPrint("Erreur export Excel: $e");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur lors de l\'export Excel : $e', style: const TextStyle(color: Colors.white)), backgroundColor: Colors.red),
        );
      }
    }
  }

  void refreshData() {
    _dataSubscription?.cancel();
    _restSubscription?.cancel();
    _usbSubscription?.cancel();
    _renderTimer?.cancel();
    _offlineSyncQueue.clear();
    setState(() {
      dataPoints = [];
      _minX = null;
      _maxX = null;
      _dataMaxX = 60.0;
      _firstDataReceivedTime = null;
    });
    _startExpansionTimer();
    _setupDataStream();
  }

  Future<void> clearDataAndRefresh() async {
    _dataSubscription?.cancel();
    _restSubscription?.cancel();
    _usbSubscription?.cancel();
    _renderTimer?.cancel();
    
    // Suppression des données sur Firebase
    if (dbRef != null) {
      try {
        await dbRef!.remove();
      } catch (e) {
        debugPrint("Erreur lors de la suppression native Firebase: $e");
      }
    }
    
    // REST Fallback pour assurer la suppression (utile sur Windows si le SDK natif a des soucis)
    try {
      final response = await http.delete(Uri.parse('https://drone-monitoring-g3-default-rtdb.firebaseio.com/flight_data.json'));
      if (response.statusCode != 200) {
        debugPrint("Échec du fallback REST pour suppression: ${response.statusCode}");
      }
    } catch (e) {
      debugPrint("Erreur lors du fallback REST Firebase: $e");
    }
    
    setState(() {
      dataPoints = [];
      _minX = null;
      _maxX = null;
      _dataMaxX = 60.0;
      _firstDataReceivedTime = null;
    });
    
    _startExpansionTimer();
    _setupDataStream();
  }

  void loadReviewData(List<dynamic> telemetry) {
    _dataSubscription?.cancel();
    _restSubscription?.cancel();
    _usbSubscription?.cancel();
    _renderTimer?.cancel();
    _expansionTimer?.cancel();
    
    setState(() {
      dataPoints = telemetry.where((e) => e != null && e is Map).map((e) {
        final map = Map<String, dynamic>.from(e);
        
        // Robust timestamp parsing
        try {
          if (map['timestamp'] is String) {
            map['timestamp'] = DateTime.parse(map['timestamp']);
          } else if (map['timestamp'] is Timestamp) {
            map['timestamp'] = (map['timestamp'] as Timestamp).toDate();
          } else if (map['timestamp'] == null) {
            // Fallback for null timestamp
            map['timestamp'] = DateTime.now();
          }
        } catch (e) {
          map['timestamp'] = DateTime.now();
        }

        // Ensure numbers are doubles (Firestore might return int)
        map.forEach((key, value) {
          if (value is int && key != 'timestamp') {
            map[key] = value.toDouble();
          }
        });

        return map;
      }).toList();

      if (dataPoints.isNotEmpty) {
        // Sort with null-safety just in case
        dataPoints.sort((a, b) {
          final tA = a['timestamp'] as DateTime?;
          final tB = b['timestamp'] as DateTime?;
          if (tA == null || tB == null) return 0;
          return tA.compareTo(tB);
        });

        final DateTime first = dataPoints.first['timestamp'] ?? DateTime.now();
        final DateTime last = dataPoints.last['timestamp'] ?? DateTime.now();
        _dataMaxX = max(60.0, last.difference(first).inSeconds.toDouble());
        _minX = 0;
        _maxX = _dataMaxX;
        
        // Ensure UI updates from the first point
        _firstDataReceivedTime = first;
      }
      
      _currentMode = 'review';
      selectedGraphIndex = null; // Reset selection to show all 4 graphs
    });
  }

  void _throttleUpdate() {
    if (dataPoints.isNotEmpty && _firstDataReceivedTime == null) {
      _firstDataReceivedTime = DateTime.now();
    }

    if (_renderTimer?.isActive ?? false) return;
    _renderTimer = Timer(const Duration(milliseconds: 100), () {
      if (mounted) {
        setState(() {
          if (dataPoints.isNotEmpty) {
            final DateTime firstTime = dataPoints.first['timestamp'] as DateTime;
            final DateTime lastTime = dataPoints.last['timestamp'] as DateTime;
            final double dataDuration = lastTime.difference(firstTime).inSeconds.toDouble();
            final double elapsed = _firstDataReceivedTime != null ? DateTime.now().difference(_firstDataReceivedTime!).inSeconds.toDouble() : 0.0;
            _dataMaxX = max(60.0, max(dataDuration, elapsed));
          }
        });
      }
    });
  }

  void _setupDataStream() {
    if (_currentMode == 'local') {
      _setupUsbStream();
      return;
    }

    if (kIsWeb || Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows) {
      if (dbRef == null) return;
      try {
        _dataSubscription = dbRef!.onValue.listen((DatabaseEvent event) {
          final snapshot = event.snapshot;
          if (snapshot.exists) {
            Map<dynamic, dynamic> values = snapshot.value as Map<dynamic, dynamic>;
            List<Map<String, dynamic>> tempData = [];
            values.forEach((key, val) {
              tempData.add({
                "timestamp": DateTime.parse(val['timestamp']),
                "altitude": val['altitude']?.toDouble(),
                "vz": val['vz']?.toDouble(),
                "vx": val['vx']?.toDouble(),
                "vy": val['vy']?.toDouble(),
                "roll": val['roll']?.toDouble(),
                "pitch": val['pitch']?.toDouble(),
                "yaw": val['yaw']?.toDouble(),
                "temperature": val['temperature']?.toDouble(),
                "latitude": val['latitude']?.toDouble(),
                "longitude": val['longitude']?.toDouble(),
              });
            });
            tempData.sort((a, b) => a['timestamp'].compareTo(b['timestamp']));
            
            final now = DateTime.now();
            if (_lastDataIngestedTime != null && 
                now.difference(_lastDataIngestedTime!).inMilliseconds < _minUpdateIntervalMs) {
              return; 
            }
            _lastDataIngestedTime = now;
            dataPoints = tempData;
            _throttleUpdate();
          }
        }, onError: (error) {
          debugPrint("Erreur d'écoute du stream Firebase: $error");
        });
      } catch (e) {
        debugPrint("Erreur au setup du stream Firebase: $e");
      }
    } else {
      _setupSseStream('https://drone-monitoring-g3-default-rtdb.firebaseio.com/flight_data.json', isLocal: false);
    }
  }

  void _setupUsbStream() {
    _usbSubscription = UsbService().dataStream.listen((Map<String, dynamic> data) {
      if (data.isEmpty) return;
      
      final now = DateTime.now();
      if (_lastDataIngestedTime != null && 
          now.difference(_lastDataIngestedTime!).inMilliseconds < _minUpdateIntervalMs) {
        return; // Downsample for UI
      }
      _lastDataIngestedTime = now;

      try {
        if (mounted) {
          _offlineSyncQueue.add(Map<String, dynamic>.from(data));
          _trySyncOfflineQueue();
          
          dataPoints.add({
            "timestamp": DateTime.parse(data['timestamp']),
            "altitude": data['altitude']?.toDouble(),
            "vz": data['vz']?.toDouble(),
            "vx": data['vx']?.toDouble(),
            "vy": data['vy']?.toDouble(),
            "roll": data['roll']?.toDouble(),
            "pitch": data['pitch']?.toDouble(),
            "yaw": data['yaw']?.toDouble(),
            "temperature": data['temperature']?.toDouble(),
            "latitude": data['latitude']?.toDouble(),
            "longitude": data['longitude']?.toDouble(),
          });
          _throttleUpdate();
        }
      } catch (e) {
        debugPrint("Erreur stream USB: $e");
      }
    });
  }

  void _setupSseStream(String url, {bool isLocal = false}) async {
    final client = http.Client();
    final request = http.Request('GET', Uri.parse(url));
    request.headers['Accept'] = 'text/event-stream';
    try {
      final response = await client.send(request);
      _restSubscription = response.stream.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.startsWith('data: ')) {
           final jsonData = line.substring(6);
           if (jsonData == 'null') return;
           try {
             final parsed = json.decode(jsonData);
             if (parsed is! Map) return;
             final path = parsed['path'];
             final data = parsed['data'];
             if (data == null) return;
             
             // Mise en file d'attente pour synchronisation Firebase Bulk Update
             if (isLocal && data is Map) {
               _offlineSyncQueue.add(Map<String, dynamic>.from(data));
               _trySyncOfflineQueue();
             }
             
             if (path == '/') {
               Map<dynamic, dynamic> rawVals = data;
               List<Map<String, dynamic>> tempData = [];
               rawVals.forEach((key, rawVal) {
                  Map<dynamic, dynamic> val = rawVal as Map<dynamic, dynamic>;
                  tempData.add({
                    "timestamp": DateTime.parse(val['timestamp']),
                    "altitude": val['altitude']?.toDouble(),
                    "vz": val['vz']?.toDouble(),
                    "vx": val['vx']?.toDouble(),
                    "vy": val['vy']?.toDouble(),
                    "roll": val['roll']?.toDouble(),
                    "pitch": val['pitch']?.toDouble(),
                    "yaw": val['yaw']?.toDouble(),
                    "temperature": val['temperature']?.toDouble(),
                    "latitude": val['latitude']?.toDouble(),
                    "longitude": val['longitude']?.toDouble(),
                  });
               });
               tempData.sort((a,b) => a['timestamp'].compareTo(b['timestamp']));
               dataPoints = tempData;
             } else {
               Map<dynamic, dynamic> val = data as Map<dynamic, dynamic>;
               dataPoints.add({
                    "timestamp": DateTime.parse(val['timestamp']),
                    "altitude": val['altitude']?.toDouble(),
                    "vz": val['vz']?.toDouble(),
                    "vx": val['vx']?.toDouble(),
                    "vy": val['vy']?.toDouble(),
                    "roll": val['roll']?.toDouble(),
                    "pitch": val['pitch']?.toDouble(),
                    "yaw": val['yaw']?.toDouble(),
                    "temperature": val['temperature']?.toDouble(),
                    "latitude": val['latitude']?.toDouble(),
                    "longitude": val['longitude']?.toDouble(),
                  });
             }
             final now = DateTime.now();
             if (_lastDataIngestedTime != null && 
                 now.difference(_lastDataIngestedTime!).inMilliseconds < _minUpdateIntervalMs) {
               return; 
             }
             _lastDataIngestedTime = now;
             _throttleUpdate();
           } catch(e) {
             debugPrint("Erreur Data JSON: $e");
           }
        }
      });
    } catch(e) {
      debugPrint("API REST Exception: $e");
    }
  }

  List<FlSpot> mapToSpots(List<Map<String, dynamic>> points, String key) {
    if (points.isEmpty) return [];
    final List<FlSpot> result = [];
    final DateTime firstTime = points.first['timestamp'];
    
    // Adaptive sampling: target ~1200 points for smooth rendering
    int step = (points.length / 1200).ceil();
    if (step < 1) step = 1;

    for (int i = 0; i < points.length; i += step) {
      final e = points[i];
      final double seconds = e['timestamp']
          .difference(firstTime)
          .inMilliseconds / 1000.0;
      
      if (i > 0) {
        final prev = points[i - step];
        final diff = e['timestamp'].difference(prev['timestamp']).inSeconds;
        if (diff >= 2) { // Set to 2s for high precision (line breaks if data is missing for >2s)
          result.add(FlSpot.nullSpot);
        }
      }
      if (e[key] == null) {
        result.add(FlSpot.nullSpot);
      } else {
        result.add(FlSpot(seconds, (e[key] as num).toDouble()));
      }
    }
    return result;
  }

  List<FlSpot> mapToTotalSpeedSpots(List<Map<String, dynamic>> points) {
    if (points.isEmpty) return [];
    final List<FlSpot> result = [];
    final DateTime firstTime = points.first['timestamp'];
    
    int step = (points.length / 1200).ceil();
    if (step < 1) step = 1;

    for (int i = 0; i < points.length; i += step) {
      final e = points[i];
      final double seconds = e['timestamp']
          .difference(firstTime)
          .inMilliseconds / 1000.0;
      
      if (i > 0) {
        final prev = points[i - step];
        final diff = e['timestamp'].difference(prev['timestamp']).inSeconds;
        if (diff >= 2) {
          result.add(FlSpot.nullSpot);
        }
      }
      
      final vx = e['vx'] as num?;
      final vy = e['vy'] as num?;
      final vz = e['vz'] as num?;
      if (vx == null || vy == null || vz == null) {
        result.add(FlSpot.nullSpot);
      } else {
        final totalSpeed = sqrt(vx * vx + vy * vy + vz * vz);
        result.add(FlSpot(seconds, totalSpeed));
      }
    }
    return result;
  }

  List<FlSpot> mapToHorizontalSpeedSpots(List<Map<String, dynamic>> points) {
    if (points.isEmpty) return [];
    final List<FlSpot> result = [];
    final DateTime firstTime = points.first['timestamp'];
    
    int step = (points.length / 1200).ceil();
    if (step < 1) step = 1;

    for (int i = 0; i < points.length; i += step) {
      final e = points[i];
      final double seconds = e['timestamp']
          .difference(firstTime)
          .inMilliseconds / 1000.0;
      
      if (i > 0) {
        final prev = points[i - step];
        final diff = e['timestamp'].difference(prev['timestamp']).inSeconds;
        if (diff >= 2) {
          result.add(FlSpot.nullSpot);
        }
      }
      
      final vx = e['vx'] as num?;
      final vy = e['vy'] as num?;
      if (vx == null || vy == null) {
        result.add(FlSpot.nullSpot);
      } else {
        final horizontalSpeed = sqrt(vx * vx + vy * vy);
        result.add(FlSpot(seconds, horizontalSpeed));
      }
    }
    return result;
  }
  LineTouchTooltipData _buildTooltipData(String title, List<String> labels, List<String> units, bool isDark) {
    return LineTouchTooltipData(
      getTooltipColor: (touchedSpot) => isDark ? const Color(0xFF171A21).withValues(alpha: 0.85) : Colors.grey.shade100,
      fitInsideHorizontally: true,
      fitInsideVertically: true,
      getTooltipItems: (List<LineBarSpot> touchedSpots) {
        return touchedSpots.map((LineBarSpot touchedSpot) {
          final textStyle = TextStyle(
            color: touchedSpot.bar.color ?? (isDark ? Colors.white : Colors.black),
            fontWeight: FontWeight.bold,
            fontSize: 11,
          );
          final minutes = (touchedSpot.x ~/ 60).toInt();
          final seconds = (touchedSpot.x % 60).toInt();
          final timeStr = '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
          
          String label = (touchedSpot.barIndex < labels.length) ? labels[touchedSpot.barIndex] : "Val";
          String unit = (touchedSpot.barIndex < units.length) ? units[touchedSpot.barIndex] : "";
          int decimals = (label.contains("Lat") || label.contains("Lon")) ? 5 : 2;
          
          if (touchedSpots.indexOf(touchedSpot) == 0) {
            return LineTooltipItem(
              '${title.toUpperCase()}\n$timeStr\n$label: ${touchedSpot.y.toStringAsFixed(decimals)}$unit',
              textStyle,
            );
          }
          return LineTooltipItem('$label: ${touchedSpot.y.toStringAsFixed(decimals)}$unit', textStyle);
        }).toList();
      },
    );
  }


  LineChartData buildChartData(String title, String yKey, Color color, bool isDark) {
    final spots = mapToSpots(dataPoints, yKey);
    final Color textColor = isDark ? Colors.white70 : Colors.black87;
    final Color borderColor = isDark ? Colors.white24 : Colors.black26;
    
    // Palette mapping for generic charts
    Color chartColor = color;
    if (yKey == "altitude") chartColor = const Color(0xFF2ECC71);
    if (yKey == "temperature") chartColor = const Color(0xFFE67E22);

    double minY = 0;
    double maxY = 10;
    if (spots.isNotEmpty) {
      double minVal = 0;
      double maxVal = 0;
      bool first = true;
      for (var s in spots) {
        if (!s.x.isNaN) {
          if (first) { minVal = s.y; maxVal = s.y; first = false; }
          else { if (s.y < minVal) minVal = s.y; if (s.y > maxVal) maxVal = s.y; }
        }
      }
      minY = (minVal - (yKey == "altitude" ? 5 : 2)).floorToDouble();
      maxY = (maxVal + (yKey == "altitude" ? 5 : 2)).ceilToDouble();
      if (minY < 0) minY = 0;
    }

    return LineChartData(
      clipData: const FlClipData.all(),
      minY: minY,
      maxY: maxY,
      lineTouchData: LineTouchData(
        enabled: true,
        touchTooltipData: _buildTooltipData(title, [yKey == "altitude" ? "Altitude" : "Temp"], [yKey == "altitude" ? " m" : " °C"], isDark),
      ),
      gridData: const FlGridData(show: false),
      titlesData: FlTitlesData(
        show: true,
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: max(1.0, (_maxX ?? _dataMaxX) / 4),
            getTitlesWidget: (value, meta) {
              final minutes = (value ~/ 60).toInt();
              final seconds = (value % 60).toInt();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('$minutes:${seconds.toString().padLeft(2, '0')}', style: TextStyle(fontSize: 10, color: textColor)),
              );
            },
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 40,
            interval: max(1.0, ((maxY - minY) / 5)).ceilToDouble(),
            getTitlesWidget: (value, meta) =>
                Text('${value.toInt()}', style: TextStyle(fontSize: 10, color: textColor)),
          ),
        ),
      ),
      borderData: FlBorderData(show: true, border: Border.all(color: borderColor)),
      minX: _minX ?? 0,
      maxX: _maxX ?? (dataPoints.isEmpty ? 60 : _dataMaxX + 0.5),
      lineBarsData: [
        LineChartBarData(
          spots: spots,
          isCurved: true,
          color: chartColor,
          barWidth: 3,
          isStrokeCapRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [chartColor.withValues(alpha: 0.3), chartColor.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      ],
    );
  }

  LineChartData buildChartDataVitesse(bool isDark) {
    final vzSpots = mapToSpots(dataPoints, 'vz');
    final totalSpots = mapToTotalSpeedSpots(dataPoints);
    final horizontalSpots = mapToHorizontalSpeedSpots(dataPoints);
    final Color textColor = isDark ? Colors.white70 : Colors.black87;
    final Color borderColor = isDark ? Colors.white24 : Colors.black26;

    final Color colorVz = const Color(0xFFFF4D4D);
    final Color colorTot = const Color(0xFF00E5FF);
    final Color colorVol = const Color(0xFFFF00FF);

    double minY = 0;
    double maxY = 20;
    if (dataPoints.isNotEmpty) {
      double minVal = 0;
      double maxVal = 0;
      for (var p in dataPoints) {
        if (p['vz'] == null || p['vx'] == null || p['vy'] == null) continue;
        double v1 = (p['vz'] as num).toDouble();
        double v2 = (p['vx'] as num).toDouble();
        double v3 = (p['vy'] as num).toDouble();
        double horizontalV = sqrt(v2*v2 + v3*v3);
        double totalSpeed = sqrt(v1*v1 + v2*v2 + v3*v3);
        
        if (v1 < minVal) minVal = v1;
        
        if (v1 > maxVal) maxVal = v1;
        if (horizontalV > maxVal) maxVal = horizontalV;
        if (totalSpeed > maxVal) maxVal = totalSpeed;
      }
      minY = (minVal < 0 ? minVal - 5 : 0).floorToDouble();
      maxY = (maxVal + 5).ceilToDouble();
    }

    return LineChartData(
      clipData: const FlClipData.all(),
      minY: minY,
      maxY: maxY,
      lineTouchData: LineTouchData(
        enabled: true,
        touchTooltipData: _buildTooltipData("VITESSES", ["Totale", "Verticale", "De vol"], [" m/s", " m/s", " m/s"], isDark),
      ),
      gridData: const FlGridData(show: false),
      titlesData: FlTitlesData(
        show: true,
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: max(1.0, (_maxX ?? _dataMaxX) / 4),
            getTitlesWidget: (value, meta) {
              final minutes = (value ~/ 60).toInt();
              final seconds = (value % 60).toInt();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('$minutes:${seconds.toString().padLeft(2, '0')}', style: TextStyle(fontSize: 10, color: textColor)),
              );
            },
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 40,
            interval: max(1.0, ((maxY - minY) / 5)).ceilToDouble(),
            getTitlesWidget: (value, meta) =>
                Text('${value.toInt()}', style: TextStyle(fontSize: 10, color: textColor)),
          ),
        ),
      ),
      borderData: FlBorderData(show: true, border: Border.all(color: borderColor)),
      minX: _minX ?? 0,
      maxX: _maxX ?? (dataPoints.isEmpty ? 60 : _dataMaxX + 0.5),
      lineBarsData: [
        // Magnitude order: Total speed first (background)
        LineChartBarData(
          spots: totalSpots,
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorTot,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorTot.withValues(alpha: 0.2), colorTot.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
        LineChartBarData(
          spots: vzSpots,
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorVz,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorVz.withValues(alpha: 0.2), colorVz.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
        LineChartBarData(
          spots: horizontalSpots,
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorVol,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorVol.withValues(alpha: 0.2), colorVol.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      ],
    );
  }

  LineChartData buildChartDataPosition3D(bool isDark) {
    final altSpots = mapToSpots(dataPoints, 'altitude');
    final latSpots = mapToSpots(dataPoints, 'latitude');
    final lonSpots = mapToSpots(dataPoints, 'longitude');
    final Color textColor = isDark ? Colors.white70 : Colors.black87;
    final Color borderColor = isDark ? Colors.white24 : Colors.black26;
    
    final Color colorAlt = const Color(0xFF2ECC71);
    final Color colorLat = const Color(0xFFF1C40F);
    final Color colorLon = const Color(0xFFD4AC0D);

    double minY = 0;
    double maxY = 120;
    if (dataPoints.isNotEmpty) {
      double minVal = 100000.0;
      double maxVal = -100000.0;
      for (var p in dataPoints) {
        if (p['altitude'] != null) {
          double a = (p['altitude'] as num).toDouble();
          if (a < minVal) minVal = a;
          if (a > maxVal) maxVal = a;
        }
        if (p['latitude'] != null) {
          double lat = (p['latitude'] as num).toDouble();
          if (lat < minVal) minVal = lat;
          if (lat > maxVal) maxVal = lat;
        }
        if (p['longitude'] != null) {
          double lon = (p['longitude'] as num).toDouble();
          if (lon < minVal) minVal = lon;
          if (lon > maxVal) maxVal = lon;
        }
      }
      minY = (minVal - 5).floorToDouble();
      maxY = (maxVal + 5).ceilToDouble();
    }

    return LineChartData(
      clipData: const FlClipData.all(),
      minY: minY,
      maxY: maxY,
      lineTouchData: LineTouchData(
        enabled: true,
        touchTooltipData: _buildTooltipData("POSITION GPS", ["Altitude", "Latitude", "Longitude"], [" m", "", ""], isDark),
      ),
      gridData: const FlGridData(show: false),
      titlesData: FlTitlesData(
        show: true,
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: max(1.0, (_maxX ?? _dataMaxX) / 4),
            getTitlesWidget: (value, meta) {
              final minutes = (value ~/ 60).toInt();
              final seconds = (value % 60).toInt();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('$minutes:${seconds.toString().padLeft(2, '0')}', style: TextStyle(fontSize: 10, color: textColor)),
              );
            },
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 40,
            interval: max(1.0, ((maxY - minY) / 5)).ceilToDouble(),
            getTitlesWidget: (value, meta) =>
                Text('${value.toInt()}', style: TextStyle(fontSize: 10, color: textColor)),
          ),
        ),
      ),
      borderData: FlBorderData(show: true, border: Border.all(color: borderColor)),
      minX: _minX ?? 0,
      maxX: _maxX ?? (dataPoints.isEmpty ? 60 : _dataMaxX + 0.5),
      lineBarsData: [
        // Magnitude order: Altitude first (background)
        LineChartBarData(
          spots: altSpots,
          isCurved: false,
          color: colorAlt,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorAlt.withValues(alpha: 0.2), colorAlt.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
        LineChartBarData(
          spots: latSpots,
          isCurved: false,
          color: colorLat,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorLat.withValues(alpha: 0.2), colorLat.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
        LineChartBarData(
          spots: lonSpots,
          isCurved: false,
          color: colorLon,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorLon.withValues(alpha: 0.2), colorLon.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      ],
    );
  }

  LineChartData buildChartDataTemperature(bool isDark) {
    final spots = mapToSpots(dataPoints, 'temperature');
    final Color textColor = isDark ? Colors.white70 : Colors.black87;
    final Color borderColor = isDark ? Colors.white24 : Colors.black26;
    
    final Color colorTemp = const Color(0xFFE67E22);

    double minY = 0;
    double maxY = 40;

    if (dataPoints.isNotEmpty) {
      double minVal = 1000;
      double maxVal = -1000;
      bool hasValid = false;
      for (var s in spots) {
        if (!s.x.isNaN) {
          if (s.y < minVal) minVal = s.y;
          if (s.y > maxVal) maxVal = s.y;
          hasValid = true;
        }
      }
      if (hasValid) {
        minY = (minVal - 5).floorToDouble();
        maxY = (maxVal + 5).ceilToDouble();
      }
      if (minY < 0) minY = 0;
    }

    return LineChartData(
      clipData: const FlClipData.all(),
      minY: minY,
      maxY: maxY,
      lineTouchData: LineTouchData(
        enabled: true,
        touchTooltipData: _buildTooltipData("TEMPÉRATURE", ["Temp"], [" °C"], isDark),
      ),
      gridData: const FlGridData(show: false),
      titlesData: FlTitlesData(
        show: true,
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: max(1.0, (_maxX ?? _dataMaxX) / 4),
            getTitlesWidget: (value, meta) {
              final minutes = (value ~/ 60).toInt();
              final seconds = (value % 60).toInt();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('$minutes:${seconds.toString().padLeft(2, '0')}', style: TextStyle(fontSize: 10, color: textColor)),
              );
            },
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 40,
            interval: max(1.0, ((maxY - minY) / 5)).ceilToDouble(),
            getTitlesWidget: (value, meta) =>
                Text('${value.toInt()}', style: TextStyle(fontSize: 10, color: textColor)),
          ),
        ),
      ),
      borderData: FlBorderData(show: true, border: Border.all(color: borderColor)),
      minX: _minX ?? 0,
      maxX: _maxX ?? (dataPoints.isEmpty ? 60 : _dataMaxX + 0.5),
      lineBarsData: [
        LineChartBarData(
          spots: spots,
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorTemp,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [
                colorTemp.withValues(alpha: 0.2),
                colorTemp.withValues(alpha: 0.05),
              ],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      ],
    );
  }

  LineChartData buildChartDataOrientation(bool isDark) {
    final Color textColor = isDark ? Colors.white70 : Colors.black87;
    final Color borderColor = isDark ? Colors.white24 : Colors.black26;
    
    final Color colorRoll = const Color(0xFF76D7C4);
    final Color colorPitch = const Color(0xFFF39C12);
    final Color colorYaw = const Color(0xFF9B59B6);

    double minY = -180;
    double maxY = 180;
    
    if (dataPoints.isNotEmpty) {
      double minVal = 1000;
      double maxVal = -1000;
      for (var p in dataPoints) {
        if (p['roll'] != null) {
          double r = (p['roll'] as num).toDouble();
          if (r < minVal) minVal = r; if (r > maxVal) maxVal = r;
        }
        if (p['pitch'] != null) {
          double pt = (p['pitch'] as num).toDouble();
          if (pt < minVal) minVal = pt; if (pt > maxVal) maxVal = pt;
        }
        if (p['yaw'] != null) {
          double yw = (p['yaw'] as num).toDouble();
          if (yw < minVal) minVal = yw; if (yw > maxVal) maxVal = yw;
        }
      }
      minY = (minVal - 10).floorToDouble();
      maxY = (maxVal + 10).ceilToDouble();
    }

    return LineChartData(
      clipData: const FlClipData.all(),
      minY: minY,
      maxY: maxY,
      lineTouchData: LineTouchData(
        enabled: true,
        touchTooltipData: _buildTooltipData("ORIENTATION", ["Yaw", "Pitch", "Roll"], [" °", " °", " °"], isDark),
      ),
      gridData: const FlGridData(show: false),
      titlesData: FlTitlesData(
        show: true,
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: max(1.0, (_maxX ?? _dataMaxX) / 4),
            getTitlesWidget: (value, meta) {
              final minutes = (value ~/ 60).toInt();
              final seconds = (value % 60).toInt();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('$minutes:${seconds.toString().padLeft(2, '0')}', style: TextStyle(fontSize: 10, color: textColor)),
              );
            },
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 40,
            interval: max(1.0, ((maxY - minY) / 5)).ceilToDouble(),
            getTitlesWidget: (value, meta) =>
                Text('${value.toInt()}', style: TextStyle(fontSize: 10, color: textColor)),
          ),
        ),
      ),
      borderData: FlBorderData(show: true, border: Border.all(color: borderColor)),
      minX: _minX ?? 0,
      maxX: _maxX ?? (dataPoints.isEmpty ? 60 : _dataMaxX + 0.5),
      lineBarsData: [
        // Magnitude order (approximate): Yaw often largest
        LineChartBarData(
          spots: mapToSpots(dataPoints, 'yaw'),
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorYaw,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorYaw.withValues(alpha: 0.2), colorYaw.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
        LineChartBarData(
          spots: mapToSpots(dataPoints, 'pitch'),
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorPitch,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorPitch.withValues(alpha: 0.2), colorPitch.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
        LineChartBarData(
          spots: mapToSpots(dataPoints, 'roll'),
          isCurved: true,
          curveSmoothness: 0.35,
          preventCurveOverShooting: true,
          color: colorRoll,
          barWidth: 2.2,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [colorRoll.withValues(alpha: 0.2), colorRoll.withValues(alpha: 0.05)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      ],
    );
  }

  Widget buildLegendOverlay(String title, Map<String, Color> items, bool isDark) {
    Color bgColor = isDark ? const Color(0xFF171A21).withAlpha(204) : Colors.white.withAlpha(204);
    Color textColor = isDark ? Colors.white70 : Colors.black87;
    Color titleColor = isDark ? Colors.white : Colors.black87;
    Color borderColor = isDark ? Colors.white24 : Colors.black12;

    return Positioned(
      top: 4,
      left: 45, // Décalé pour ne pas superposer les nombres de l'axe Y
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: borderColor)
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 10, color: titleColor)),
            ...items.entries.map((entry) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 8, height: 8, color: entry.value, margin: const EdgeInsets.only(right: 4)),
                Text(entry.key, style: TextStyle(fontSize: 9, color: textColor)),
              ],
            )).toList(),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebarItem(String title, String value, Color indicatorColor) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: indicatorColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: indicatorColor.withValues(alpha: 0.5), blurRadius: 4, spreadRadius: 1)
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title.toUpperCase(),
                  style: const TextStyle(
                    fontFamily: 'Roboto', // Fallback font
                    color: Color(0xFF94A3B8),
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: const TextStyle(
                fontFamily: 'monospace',
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar(double sidebarWidth) {
    final hasData = dataPoints.isNotEmpty;
    final last = hasData ? dataPoints.last : null;

    final String altStr = last != null && last['altitude'] != null ? '${last['altitude'].toStringAsFixed(1)} m' : '--';
    final double vx = last != null && last['vx'] != null ? last['vx'] : 0.0;
    final double vy = last != null && last['vy'] != null ? last['vy'] : 0.0;
    final double vz = last != null && last['vz'] != null ? last['vz'] : 0.0;
    final double totalV = sqrt(vx*vx + vy*vy + vz*vz);
    final double horizontalV = sqrt(vx*vx + vy*vy);
    final String vzStr = last != null && last['vz'] != null ? '${vz.toStringAsFixed(1)} m/s' : '--';
    final String horzVStr = last != null && (last['vx'] != null || last['vy'] != null) ? '${horizontalV.toStringAsFixed(1)} m/s' : '--';
    final String totVStr = last != null && (last['vx'] != null || last['vy'] != null || last['vz'] != null) ? '${totalV.toStringAsFixed(1)} m/s' : '--';
    final String rollStr = last != null && last['roll'] != null ? '${last['roll'].toStringAsFixed(1)}°' : '--';
    final String pitchStr = last != null && last['pitch'] != null ? '${last['pitch'].toStringAsFixed(1)}°' : '--';
    final String yawStr = last != null && last['yaw'] != null ? '${last['yaw'].toStringAsFixed(1)}°' : '--';
    final String tempStr = last != null && last['temperature'] != null ? '${last['temperature'].toStringAsFixed(1)} °C' : '--';
    final String latStr = last != null && last['latitude'] != null ? last['latitude'].toStringAsFixed(5) : '--';
    final String lonStr = last != null && last['longitude'] != null ? last['longitude'].toStringAsFixed(5) : '--';

    return AnimatedContainer(
      duration: Duration(milliseconds: _isDragging ? 0 : 300), // Pas d'animation pendant le drag !
      curve: Curves.easeInOut,
      width: _showTelemetry ? sidebarWidth : 0,
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A), // Slate 900
      ),
      clipBehavior: Clip.hardEdge,
      child: SingleChildScrollView(
         child: SizedBox(
           width: sidebarWidth, // Maintient la mise en page à la largeur complète pour éviter un rendu moche pendant une animation/changement de taille
           child: Padding(
             padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 12.0),
             child: Column(
               crossAxisAlignment: CrossAxisAlignment.start,
               children: [
                 const Padding(
                   padding: EdgeInsets.only(bottom: 16.0, top: 2.0),
                   child: Text("DONNÉES \u2022", style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, letterSpacing: 2, fontSize: 12)),
                 ),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Altitude", altStr, const Color(0xFF2ECC71))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Vitesse verticale", vzStr, const Color(0xFFFF4D4D))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Vitesse de vol", horzVStr, const Color(0xFFFF00FF))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Vitesse totale", totVStr, const Color(0xFF00E5FF))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Roll", rollStr, const Color(0xFF76D7C4))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Pitch", pitchStr, const Color(0xFFF39C12))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Yaw", yawStr, const Color(0xFF9B59B6))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Température", tempStr, const Color(0xFFE67E22))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Latitude", latStr, const Color(0xFFF1C40F))),
                 Padding(padding: const EdgeInsets.only(bottom: 16.0), child: _buildSidebarItem("Longitude", lonStr, const Color(0xFFD4AC0D))),
               ],
             ),
           ),
         ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isWide = MediaQuery.of(context).size.width > 800;
    
    // Contrainte de la largeur de la sidebar redimensionnable
    double maxSidebarWidth = MediaQuery.of(context).size.width * 0.5; // Max 50% de l'écran
    double currentWidth = _customSidebarWidth.clamp(100.0, maxSidebarWidth);

    Widget buildChartContent(int index, {bool isDark = false}) {
      switch (index) {
        case 0:
          return Stack(
            fit: StackFit.expand,
            children: [
              buildLegendOverlay("Position GPS", {
                "Altitude (m)": const Color(0xFF2ECC71),
                "Latitude": const Color(0xFFF1C40F),
                "Longitude": const Color(0xFFD4AC0D)
              }, isDark),
              Padding(
                padding: const EdgeInsets.only(right: 18, left: 12, top: 4, bottom: 2),
                child: LineChart(buildChartDataPosition3D(isDark)),
              ),
            ],
          );
        case 1:
          return Stack(
            fit: StackFit.expand,
            children: [
              buildLegendOverlay("Vitesse", {"Vitesse verticale": const Color(0xFFFF4D4D), "Vitesse totale": const Color(0xFF00E5FF), "Vitesse de vol": const Color(0xFFFF00FF)}, isDark),
              Padding(
                padding: const EdgeInsets.only(right: 18, left: 12, top: 4, bottom: 2),
                child: LineChart(buildChartDataVitesse(isDark)),
              ),
            ],
          );
        case 2:
          return Stack(
            fit: StackFit.expand,
            children: [
              buildLegendOverlay("Orientation", {
                "Roll": const Color(0xFF76D7C4),
                "Pitch": const Color(0xFFF39C12),
                "Yaw": const Color(0xFF9B59B6),
              }, isDark),
              Padding(
                padding: const EdgeInsets.only(right: 18, left: 12, top: 4, bottom: 2),
                child: LineChart(buildChartDataOrientation(isDark)),
              ),
            ],
          );
        case 3:
          return Stack(
            fit: StackFit.expand,
            children: [
              buildLegendOverlay("Température", {"Temp (°C)": const Color(0xFFE67E22)}, isDark),
              Padding(
                padding: const EdgeInsets.only(right: 18, left: 12, top: 4, bottom: 2),
                child: LineChart(buildChartDataTemperature(isDark)),
              ),
            ],
          );
        default:
          return const SizedBox();
      }
    }

    String getGraphTitle(int index) {
      switch (index) {
        case 0: return "Position GPS";
        case 1: return "Vitesse";
        case 2: return "Orientation";
        case 3: return "Température";
        default: return "";
      }
    }

    Widget buildClickableCard(int index, {bool expandToFit = false}) {
      Widget content = buildChartContent(index, isDark: true);
      double cardHeight = isWide ? 250 : 200;

      // We wrap the chart content in IgnorePointer for all clickable cards.
      // This ensures the GestureDetector on the Card catches the tap for zooming/selection,
      // even for the secondary charts on the right column.
      Widget cardContent = IgnorePointer(
        child: expandToFit ? content : SizedBox(height: cardHeight, child: content),
      );

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => selectedGraphIndex = index),
        child: Card(
          key: ValueKey(getGraphTitle(index)),
          elevation: 2,
          margin: EdgeInsets.zero,
          color: const Color(0xFF1B2838),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.05), width: 1),
          ),
          child: cardContent,
        ),
      );
    }

    Widget buildMainContent() {
      if (selectedGraphIndex == null) {
        if (isWide) {
          return GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              childAspectRatio: 1.5,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: 4,
            itemBuilder: (context, index) => buildClickableCard(index, expandToFit: true),
          );
        } else {
          return ListView.separated(
            padding: const EdgeInsets.all(8),
            itemCount: 4,
            separatorBuilder: (context, index) => const SizedBox(height: 12),
            itemBuilder: (context, index) => buildClickableCard(index, expandToFit: false),
          );
        }
      } else {
        return Flex(
          direction: isWide ? Axis.horizontal : Axis.vertical,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 4, // augmenter la largeur relative du graphique principal
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: Card(
                  elevation: 4,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                  clipBehavior: Clip.antiAlias,
                  child: Screenshot(
                    controller: screenshotController,
                    child: Container(
                      color: Colors.white, // Blanc pur façon Word
                      padding: const EdgeInsets.all(12.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              IconButton(
                                icon: const Icon(Icons.arrow_back, color: Colors.black87),
                                onPressed: () => setState(() => selectedGraphIndex = null),
                              ),
                              Flexible(
                                child: Text(
                                  getGraphTitle(selectedGraphIndex!),
                                  style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black87, fontSize: 18),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Expanded(child: buildChartContent(selectedGraphIndex!, isDark: false)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (isWide) ...[
              const SizedBox(width: 4),
              Expanded(
                flex: 1,
                child: Column(
                  children: List.generate(4, (index) {
                    if (index == selectedGraphIndex) return const SizedBox.shrink();
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8.0, bottom: 8.0, right: 8.0),
                        child: buildClickableCard(index, expandToFit: true), 
                      ),
                    );
                  }).where((widget) => widget is! SizedBox).toList(),
                ),
              ),
            ]
          ],
        );
      }
    }

    Widget rightPane = Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
          color: const Color(0xFF1B2838),
          child: Row(
            children: [
              IconButton(
                icon: Icon(_showTelemetry ? Icons.menu_open : Icons.menu, color: const Color(0xFF66C0F4), size: 28,),
                tooltip: _showTelemetry ? "Masquer la Télémétrie" : "Afficher la Télémétrie",
                onPressed: () => setState(() => _showTelemetry = !_showTelemetry),
              ),
              const SizedBox(width: 4),
              IconButton(
                icon: const Icon(Icons.camera_alt, color: Color(0xFFC7D5E0), size: 20),
                tooltip: "Capturer et Partager",
                onPressed: _takeScreenshot,
              ),
              const SizedBox(width: 8),
              if (MediaQuery.of(context).size.width > 400)
                Text(
                  '${(_minX ?? 0).toInt()}s',
                  style: const TextStyle(color: Color(0xFFC7D5E0), fontWeight: FontWeight.bold, fontSize: 12),
                ),
              Expanded(
                child: RangeSlider(
                  min: 0,
                  max: _dataMaxX,
                  values: RangeValues(_minX ?? 0, _maxX ?? _dataMaxX),
                  activeColor: const Color(0xFF66C0F4),
                  inactiveColor: Colors.black26,
                  onChanged: (values) {
                    setState(() {
                      _minX = values.start;
                      _maxX = values.end;
                    });
                  },
                ),
              ),
              if (MediaQuery.of(context).size.width > 400)
                Text(
                  '${(_maxX ?? _dataMaxX).toInt()}s',
                  style: const TextStyle(color: Color(0xFFC7D5E0), fontWeight: FontWeight.bold, fontSize: 12),
                ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: const Color(0xFF10141B),
            child: buildMainContent(),
          ),
        ),
      ],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSidebar(currentWidth),
        // Barre permettant d'ajuster ("étendre") la largeur du menu de télémétrie par glisser-déposer
        if (_showTelemetry)
          MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (_) => setState(() => _isDragging = true),
              onHorizontalDragUpdate: (details) {
                setState(() {
                  _customSidebarWidth += details.delta.dx;
                });
              },
              onHorizontalDragEnd: (_) => setState(() => _isDragging = false),
              onHorizontalDragCancel: () => setState(() => _isDragging = false),
              child: Container(
                width: 6,
                color: const Color(0xFF10141B), // Même couleur que le fond pour se fondre mais attrapable
                child: Center(
                  child: Container(
                    width: 2,
                    color: Colors.white24, // Petite ligne visuelle pour indiquer qu'on peut drag
                  ),
                ),
              ),
            ),
          ),
        Expanded(child: rightPane),
      ],
    );
  }

  void _takeScreenshot() async {
    if (selectedGraphIndex == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Veuillez cliquer sur un graphique pour l\'afficher en plein écran et le prendre en photo (sur fond blanc).')),
        );
      }
      return;
    }

    try {
      final image = await screenshotController.capture(pixelRatio: 2.0);
      if (image == null) return;

      if (!mounted) return;

      showModalBottomSheet(
        context: context,
        backgroundColor: const Color(0xFF1B2838),
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.share, color: Color(0xFF66C0F4)),
                title: const Text("Partager le graphique", style: TextStyle(color: Colors.white)),
                onTap: () async {
                  Navigator.pop(context);
                  if (kIsWeb) {
                    final xfile = XFile.fromData(image, mimeType: 'image/png', name: 'graph_screenshot.png');
                    await SharePlus.instance.share(ShareParams(
                      files: [xfile],
                      text: 'Capture des graphiques de vol',
                    ));
                  } else {
                    final directory = await getApplicationDocumentsDirectory();
                    final imagePath = await File('${directory.path}/graph_screenshot.png').create();
                    await imagePath.writeAsBytes(image);
                    await SharePlus.instance.share(ShareParams(
                      files: [XFile(imagePath.path)],
                      text: 'Capture des graphiques de vol',
                    ));
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.save, color: Colors.greenAccent),
                title: const Text("Enregistrer le graphique", style: TextStyle(color: Colors.white)),
                onTap: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(context);
                  if (kIsWeb) {
                    final blob = html.Blob([image], 'image/png');
                    final url = html.Url.createObjectUrlFromBlob(blob);
                    html.AnchorElement(href: url)
                      ..setAttribute("download", "drone_graphique_${DateTime.now().millisecondsSinceEpoch}.png")
                      ..click();
                    html.Url.revokeObjectUrl(url);
                  } else {
                    String? outputFile = await FilePicker.saveFile(
                      dialogTitle: 'Enregistrer le graphique',
                      fileName: 'drone_graphique_${DateTime.now().millisecondsSinceEpoch}.png',
                      type: FileType.custom,
                      allowedExtensions: ['png'],
                    );

                    if (outputFile != null) {
                      final file = File(outputFile);
                      await file.writeAsBytes(image);
                      if (mounted) {
                        messenger.showSnackBar(
                          const SnackBar(
                            content: Text('Graphique enregistré !', style: TextStyle(color: Colors.white)),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    }
                  }
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    } catch (e) {
      debugPrint("Error capturing screenshot: $e");
    }
  }
}