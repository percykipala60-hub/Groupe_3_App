import 'dart:io';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:universal_html/html.dart' as html;

class ExcelService {
  static final List<String> headers = [
    'Timestamp',
    'Altitude (m)',
    'Vz (m/s)',
    'Vx (m/s)',
    'Vy (m/s)',
    'Roll (°)',
    'Pitch (°)',
    'Yaw (°)',
    'Temperature (°C)',
    'Latitude',
    'Longitude'
  ];

  /// Exporte les données de vol en format Excel (.xlsx)
  Future<void> exportToExcel(List<Map<String, dynamic>> dataPoints, String fileName) async {
    if (dataPoints.isEmpty) return;

    var excel = Excel.createExcel();
    Sheet sheetObject = excel['Telemetry'];
    excel.delete('Sheet1'); // Supprimer la feuille par défaut

    // Ajouter les en-têtes
    sheetObject.appendRow(headers.map((e) => TextCellValue(e)).toList());

    // Ajouter les données
    for (var p in dataPoints) {
      DateTime ts = p['timestamp'] is DateTime 
          ? p['timestamp'] 
          : DateTime.parse(p['timestamp'].toString());

      sheetObject.appendRow([
        TextCellValue(ts.toIso8601String()),
        DoubleCellValue(p['altitude']?.toDouble() ?? 0.0),
        DoubleCellValue(p['vz']?.toDouble() ?? 0.0),
        DoubleCellValue(p['vx']?.toDouble() ?? 0.0),
        DoubleCellValue(p['vy']?.toDouble() ?? 0.0),
        DoubleCellValue(p['roll']?.toDouble() ?? 0.0),
        DoubleCellValue(p['pitch']?.toDouble() ?? 0.0),
        DoubleCellValue(p['yaw']?.toDouble() ?? 0.0),
        DoubleCellValue(p['temperature']?.toDouble() ?? 0.0),
        DoubleCellValue(p['latitude']?.toDouble() ?? 0.0),
        DoubleCellValue(p['longitude']?.toDouble() ?? 0.0),
      ]);
    }

    var fileBytes = excel.save();
    if (fileBytes == null) return;

    if (kIsWeb) {
      final blob = html.Blob([fileBytes], 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      final url = html.Url.createObjectUrlFromBlob(blob);
      final anchor = html.AnchorElement(href: url)
        ..setAttribute("download", "$fileName.xlsx")
        ..click();
      html.Url.revokeObjectUrl(url);
    } else {
      final directory = await getTemporaryDirectory();
      final fullPath = '${directory.path}/$fileName.xlsx';
      final file = File(fullPath);
      await file.writeAsBytes(fileBytes);

      // Partager ou proposer d'enregistrer le fichier
      await Share.shareXFiles([XFile(fullPath)], text: 'Données de vol Excel');
    }
  }

  /// Importe des données depuis un fichier Excel et les convertit en liste de points
  List<Map<String, dynamic>> importFromExcel(Uint8List bytes) {
    var excel = Excel.decodeBytes(bytes);
    List<Map<String, dynamic>> dataPoints = [];

    // On cherche la feuille "Telemetry" ou on prend la première disponible
    var sheetName = excel.tables.containsKey('Telemetry') ? 'Telemetry' : excel.tables.keys.first;
    var table = excel.tables[sheetName];

    if (table == null || table.maxRows <= 1) return [];

    // On saute la première ligne (en-têtes)
    for (int i = 1; i < table.maxRows; i++) {
      var row = table.rows[i];
      if (row.isEmpty) continue;

      try {
        dataPoints.add({
          "timestamp": DateTime.parse(row[0]?.value.toString() ?? DateTime.now().toIso8601String()),
          "altitude": double.tryParse(row[1]?.value.toString() ?? '0') ?? 0.0,
          "vz": double.tryParse(row[2]?.value.toString() ?? '0') ?? 0.0,
          "vx": double.tryParse(row[3]?.value.toString() ?? '0') ?? 0.0,
          "vy": double.tryParse(row[4]?.value.toString() ?? '0') ?? 0.0,
          "roll": double.tryParse(row[5]?.value.toString() ?? '0') ?? 0.0,
          "pitch": double.tryParse(row[6]?.value.toString() ?? '0') ?? 0.0,
          "yaw": double.tryParse(row[7]?.value.toString() ?? '0') ?? 0.0,
          "temperature": double.tryParse(row[8]?.value.toString() ?? '0') ?? 0.0,
          "latitude": double.tryParse(row[9]?.value.toString() ?? '0') ?? 0.0,
          "longitude": double.tryParse(row[10]?.value.toString() ?? '0') ?? 0.0,
        });
      } catch (e) {
        debugPrint("Erreur lors du parsing de la ligne Excel $i : $e");
      }
    }

    // Trier par timestamp au cas où
    dataPoints.sort((a, b) => (a['timestamp'] as DateTime).compareTo(b['timestamp'] as DateTime));
    return dataPoints;
  }
}
