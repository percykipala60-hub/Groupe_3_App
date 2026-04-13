import 'dart:io';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:screenshot/screenshot.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:universal_html/html.dart' as html;
import 'package:file_picker/file_picker.dart';

class AnalysisScreen extends StatefulWidget {
  const AnalysisScreen({super.key});

  @override
  State<AnalysisScreen> createState() => _AnalysisScreenState();
}

class _AnalysisScreenState extends State<AnalysisScreen> {
  final ScreenshotController _screenshotController = ScreenshotController();
  Future<void> _captureAndShareScreenshot() async {
    try {
      final image = await _screenshotController.capture(
          delay: const Duration(milliseconds: 10));
      if (image == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text("Échec de la capture.")));
        }
        return;
      }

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
                leading: const Icon(Icons.share, color: Colors.blueAccent),
                title: const Text("Partager l'analyse",
                    style: TextStyle(color: Colors.white)),
                onTap: () async {
                  Navigator.pop(context);
                  final box = context.findRenderObject() as RenderBox?;
                  if (kIsWeb) {
                    final xfile = XFile.fromData(image,
                        mimeType: 'image/png', name: 'analyse_screenshot.png');
                    await SharePlus.instance.share(ShareParams(
                      files: [xfile],
                      text: 'Analyse des vols',
                    ));
                  } else {
                    final directory = await getApplicationDocumentsDirectory();
                    if (!mounted) return;
                    final imagePath =
                        await File('${directory.path}/analyse_screenshot.png')
                            .create();
                    await imagePath.writeAsBytes(image);
                    await SharePlus.instance.share(ShareParams(
                      files: [XFile(imagePath.path)],
                      text: 'Analyse des vols',
                    ));
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.save, color: Colors.greenAccent),
                title: const Text("Enregistrer l'analyse",
                    style: TextStyle(color: Colors.white)),
                onTap: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(context);
                  if (kIsWeb) {
                    final blob = html.Blob([image], 'image/png');
                    final url = html.Url.createObjectUrlFromBlob(blob);
                    html.AnchorElement(href: url)
                      ..setAttribute("download",
                          "analyse_drone_${DateTime.now().millisecondsSinceEpoch}.png")
                      ..click();
                    html.Url.revokeObjectUrl(url);
                  } else {
                    String? outputFile = await FilePicker.saveFile(
                      dialogTitle: 'Enregistrer l\'analyse',
                      fileName:
                          'analyse_drone_${DateTime.now().millisecondsSinceEpoch}.png',
                      type: FileType.custom,
                      allowedExtensions: ['png'],
                    );

                    if (outputFile != null) {
                      final file = File(outputFile);
                      await file.writeAsBytes(image);
                      if (mounted) {
                        messenger.showSnackBar(
                          const SnackBar(
                              content: Text('Analyse enregistrée !',
                                  style: TextStyle(color: Colors.white)),
                              backgroundColor: Colors.green),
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
      debugPrint("Erreur lors de la capture : $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 40,
        title: const Text('Analyse des vols', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            icon: const Icon(Icons.share),
            tooltip: 'Partager une capture',
            onPressed: _captureAndShareScreenshot,
          ),
        ],
      ),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('flights')
            .orderBy('date', descending: true)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: Text("Erreur: ${snapshot.error}"));
          }
          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return const Center(child: Text("Aucun vol enregistré."));
          }

          final flights = snapshot.data!.docs;

          return Screenshot(
            controller: _screenshotController,
            child: Container(
              color: Colors.white,
              child: DefaultTabController(
                length: 9,
                child: Column(
                  children: [
                    TabBar(
                        isScrollable: true,
                        labelColor: Colors.black,
                        unselectedLabelColor: Colors.black54,
                        tabs: const [
                          Tab(text: "Historique"),
                          Tab(text: "Altitude Max"),
                          Tab(text: "Vitesse Moy"),
                          Tab(text: "Durée"),
                          Tab(text: "Temp Max"),
                          Tab(text: "Temp Moy"),
                          Tab(text: "Roll Moy"),
                          Tab(text: "Pitch Moy"),
                          Tab(text: "Yaw Moy"),
                        ]),
                    Expanded(
                        child: TabBarView(children: [
                      _buildHistoryList(flights),
                      _buildBarChart(flights, 'max_altitude', Colors.green,
                          "Altitude (m)"),
                      _buildBarChart(
                          flights, 'avg_speed', Colors.blue, "Vitesse (m/s)"),
                      _buildBarChart(
                          flights, 'duration', Colors.orange, "Durée (s)"),
                      _buildBarChart(
                          flights, 'max_temperature', Colors.red, "Temp (°C)"),
                      _buildBarChart(flights, 'avg_temperature',
                          Colors.redAccent, "Temp (°C)"),
                      _buildBarChart(
                          flights, 'avg_roll', Colors.cyan, "Roll (°)"),
                      _buildBarChart(
                          flights, 'avg_pitch', Colors.purple, "Pitch (°)"),
                      _buildBarChart(
                          flights, 'avg_yaw', Colors.pinkAccent, "Yaw (°)"),
                    ]))
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHistoryList(List<QueryDocumentSnapshot> flights) {
    return ListView.builder(
      itemCount: flights.length,
      itemBuilder: (context, index) {
        final data = flights[index].data() as Map<String, dynamic>;
        final date = (data['date'] as Timestamp?)?.toDate() ?? DateTime.now();
        final maxAlt = data['max_altitude']?.toDouble() ?? 0.0;
        final avgSpeed = data['avg_speed']?.toDouble() ?? 0.0;
        final maxTemp = data['max_temperature']?.toDouble() ?? 0.0;
        final duration = data['duration'] ?? 0;
        final lat = data['start_latitude']?.toDouble() ?? 0.0;
        final lon = data['start_longitude']?.toDouble() ?? 0.0;

        return Card(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          elevation: 2,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Colors.black12),
          ),
          child: ListTile(
            title: Text(
                "Vol du ${date.day}/${date.month}/${date.year} à ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}",
                style: const TextStyle(color: Colors.black87)),
            subtitle: Text(
                "Durée: ${duration}s | Alt Max: ${maxAlt.toStringAsFixed(1)}m\nVit Moy: ${avgSpeed.toStringAsFixed(1)}m/s | Temp Max: ${maxTemp.toStringAsFixed(1)}°C\nPosition: Lat ${lat.toStringAsFixed(4)} / Lon ${lon.toStringAsFixed(4)}",
                style: const TextStyle(color: Colors.black54)),
            isThreeLine: true,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.visibility_outlined, color: Colors.blue),
                  tooltip: "Visualiser sur les graphiques",
                  onPressed: () {
                    final telemetry = data['telemetry'] as List<dynamic>?;
                    if (telemetry != null) {
                      Navigator.pop(context, telemetry);
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text(
                              "Aucune donnée de télémétrie complète pour ce vol."),
                          backgroundColor: Colors.orange));
                    }
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  tooltip: "Supprimer ce vol",
                  onPressed: () async {
                    bool? confirm = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        backgroundColor: const Color(0xFF1B2838),
                        title: const Text("Supprimer ?",
                            style: TextStyle(color: Colors.white)),
                        content: const Text(
                            "Voulez-vous supprimer définitivement ce vol de l'historique ?",
                            style: TextStyle(color: Colors.white70)),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text("Annuler",
                                style: TextStyle(color: Colors.grey)),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text("Supprimer",
                                style: TextStyle(color: Colors.red)),
                          ),
                        ],
                      ),
                    );

                    if (confirm == true) {
                      await flights[index].reference.delete();
                      if (mounted) {
                        setState(() {}); // Rafraîchir l'affichage
                      }
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBarChart(List<QueryDocumentSnapshot> flights, String field,
      Color color, String yAxisLabel) {
    // We take the last 10 flights, reverse them to show chronologically
    final recentFlights = flights.take(10).toList().reversed.toList();

    List<BarChartGroupData> barGroups = [];
    double maxY = 0;

    for (int i = 0; i < recentFlights.length; i++) {
      final data = recentFlights[i].data() as Map<String, dynamic>;
      final val = (data[field] as num?)?.toDouble() ?? 0.0;
      if (val > maxY) maxY = val;

      barGroups.add(BarChartGroupData(x: i, barRods: [
        BarChartRodData(
          toY: val,
          gradient: LinearGradient(
            colors: [color.withValues(alpha: 0.4), color],
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
          ),
          width: 16,
          borderRadius: BorderRadius.circular(4),
        ),
      ]));
    }

    // Give some padding to maxY
    maxY = maxY * 1.2;
    if (maxY == 0) maxY = 10;

    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Card(
        color: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.black12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text("Comparaison des 10 derniers vols",
                  style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87),
                  textAlign: TextAlign.center),
              const SizedBox(height: 24),
              Expanded(
                child: BarChart(
                  BarChartData(
                    alignment: BarChartAlignment.spaceAround,
                    maxY: maxY,
                    barTouchData: BarTouchData(
                      enabled: true,
                      touchTooltipData: BarTouchTooltipData(
                        getTooltipColor: (_) => Colors.white.withValues(alpha: 0.9),
                      ),
                    ),
                    titlesData: FlTitlesData(
                      show: true,
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          getTitlesWidget: (value, meta) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 8.0),
                              child: Text('V${value.toInt() + 1}',
                                  style: const TextStyle(
                                      fontSize: 10,
                                      color: Colors.black87,
                                      fontWeight: FontWeight.bold)),
                            );
                          },
                          reservedSize: 28,
                        ),
                      ),
                      leftTitles: AxisTitles(
                        axisNameWidget: Text(yAxisLabel,
                            style: const TextStyle(
                                fontSize: 12,
                                color: Colors.black87,
                                fontWeight: FontWeight.bold)),
                        axisNameSize: 24,
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 40,
                          getTitlesWidget: (value, meta) {
                            return Text(value.toInt().toString(),
                                style: const TextStyle(
                                    fontSize: 10, color: Colors.black54));
                          },
                        ),
                      ),
                      topTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false)),
                      rightTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false)),
                    ),
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      getDrawingHorizontalLine: (value) => const FlLine(
                          color: Colors.black12,
                          strokeWidth: 1,
                          dashArray: [4, 4]),
                    ),
                    borderData: FlBorderData(show: false),
                    barGroups: barGroups,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
