import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'usb_service.dart';
import 'graph_widget.dart';
import 'analysis_screen.dart';
import 'excel_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final GlobalKey<GraphWidgetState> _graphKey = GlobalKey<GraphWidgetState>();

  Future<void> _handleRefresh() async {
    await Future.delayed(const Duration(milliseconds: 400));
    _graphKey.currentState?.refreshData();
  }

  Future<void> _handleDelete() async {
    bool? confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1B2838),
        title: const Text("Supprimer les données ?",
            style: TextStyle(color: Colors.white)),
        content: const Text(
            "Cette action supprimera DÉFINITIVEMENT les données de vol en cours sur le Cloud. Voulez-vous continuer ?",
            style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text("Annuler", style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text("Supprimer", style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      final scaffoldMessenger = ScaffoldMessenger.of(context);
      await _graphKey.currentState?.clearDataAndRefresh();
      
      scaffoldMessenger.showSnackBar(
        const SnackBar(
          content: Text("Données Cloud effacées avec succès", style: TextStyle(color: Colors.white)),
          backgroundColor: Colors.green,
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  // Process.start(python) removed

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _showPortSelectionDialog() async {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E222A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext dialogContext) {
        return Container(
          padding: const EdgeInsets.all(16.0),
          height: MediaQuery.of(dialogContext).size.height * 0.6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text("Périphériques USB",
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold)),
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Rafraîchir la liste',
                        icon: const Icon(Icons.refresh, color: Colors.blueAccent),
                        onPressed: () => (context as Element).markNeedsBuild(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, color: Colors.grey),
                        onPressed: () => Navigator.pop(dialogContext),
                      ),
                    ],
                  ),
                ],
              ),
              const Divider(color: Colors.grey),
              if (kIsWeb)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16.0),
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blueAccent,
                      minimumSize: const Size(double.infinity, 50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    icon: const Icon(Icons.add_circle_outline,
                        color: Colors.white),
                    label: const Text("Connexion Directe Navigateur (Chrome)",
                        style: TextStyle(
                            color: Colors.white, fontWeight: FontWeight.bold)),
                    onPressed: () async {
                      Navigator.pop(dialogContext);
                      bool success = await UsbService().connectWeb();
                      if (success) {
                        _graphKey.currentState?.setMode('local');
                      } else {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                              content: Text(
                                  "Échec ou Annulation de la connexion Web Serial.",
                                  style: TextStyle(color: Colors.white)),
                              backgroundColor: Colors.red));
                        }
                      }
                    },
                  ),
                ),
              if (kIsWeb)
                Padding(
                  padding: const EdgeInsets.only(bottom: 20.0),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border:
                          Border.all(color: Colors.blueAccent.withValues(alpha: 0.3)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline,
                            color: Colors.blueAccent, size: 20),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            "Sur navigateur, vous devez autoriser manuellement le drone via la fenêtre Chrome qui apparaîtra.",
                            style:
                                TextStyle(color: Colors.white70, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: FutureBuilder<List<UsbPortInfo>>(
                  future: UsbService().getPorts(),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const CircularProgressIndicator(
                                color: Colors.blueAccent),
                            const SizedBox(height: 16),
                            const Text("Analyse des périphériques USB...",
                                style: TextStyle(
                                    color: Colors.white70, fontSize: 13)),
                          ],
                        ),
                      );
                    }
                    if (snapshot.hasError) {
                      return Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.error_outline,
                                color: Colors.red, size: 40),
                            const SizedBox(height: 8),
                            const Text("Erreur lors du scan",
                                style: TextStyle(color: Colors.white70)),
                            TextButton(
                                onPressed: () =>
                                    (context as Element).markNeedsBuild(),
                                child: const Text("Réessayer"))
                          ],
                        ),
                      );
                    }

                    final List<UsbPortInfo> ports = snapshot.data ?? [];
                    if (ports.isEmpty) {
                      return Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.usb_off,
                                color: Colors.grey.shade700, size: 48),
                            const SizedBox(height: 16),
                            const Text("Aucun périphérique détecté",
                                style: TextStyle(color: Colors.white70)),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: () =>
                                  (context as Element).markNeedsBuild(),
                              child: const Text("Scanner à nouveau",
                                  style: TextStyle(color: Colors.blueAccent)),
                            ),
                          ],
                        ),
                      );
                    }

                    return ListView.builder(
                      itemCount: ports.length,
                      itemBuilder: (context, index) {
                        final p = ports[index];

                        IconData icon = Icons.usb;
                        Color iconColor = Colors.grey;
                        if (p.isConnectable) {
                          iconColor = Colors.blueAccent;
                          icon = Icons.cable;
                          if (p.id == 'SIMULATION') icon = Icons.computer;
                        } else {
                          if (p.type == 'phone') {
                            icon = Icons.smartphone;
                          } else if (p.type == 'storage') {
                            icon = Icons.save;
                          } else {
                            icon = Icons.devices;
                          }
                        }

                        return ListTile(
                          leading: Icon(icon, color: iconColor, size: 28),
                          title: Text(p.name,
                              style: TextStyle(
                                  color: p.isConnectable
                                      ? Colors.white
                                      : Colors.white70,
                                  fontWeight: p.isConnectable
                                      ? FontWeight.bold
                                      : FontWeight.normal)),
                          subtitle: Text(
                              p.isConnectable
                                  ? "Prêt à connecter"
                                  : "Périphérique générique",
                              style:
                                  TextStyle(color: Colors.grey, fontSize: 12)),
                          onTap: () async {
                            if (!p.isConnectable) {
                              ScaffoldMessenger.of(context)
                                  .showSnackBar(SnackBar(
                                content: Text(
                                    "${p.name} n'est pas compatible pour la télémetrie.",
                                    style:
                                        const TextStyle(color: Colors.white)),
                                backgroundColor: Colors.orange,
                                duration: const Duration(seconds: 2),
                              ));
                              return;
                            }

                            Navigator.pop(dialogContext); // ferme le dialog
                            bool success = await UsbService().connect(p.id);
                            if (!mounted) return;
                            if (success) {
                              _graphKey.currentState?.setMode('local');
                            } else {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text("Échec de la connexion.",
                                          style:
                                              TextStyle(color: Colors.white)),
                                      backgroundColor: Colors.red));
                            }
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: isLandscape
            ? 35
            : null, // Diminuer la taille de l'appbar en paysage
        title: const Text('Drone Monitoring', style: TextStyle(fontSize: 16)),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Mode source de données',
            icon: const Icon(Icons.wifi_tethering),
            onSelected: (String mode) async {
              if (mode == 'local') {
                _showPortSelectionDialog();
              } else if (mode == 'simulation') {
                bool success = await UsbService().connect('SIMULATION');
                if (success) {
                  _graphKey.currentState?.setMode('local');
                }
              } else {
                _graphKey.currentState?.setMode(mode);
              }
            },
            itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
              const PopupMenuItem<String>(
                value: 'cloud',
                child: Text('☁️ Mode Cloud (Firebase)'),
              ),
              const PopupMenuItem<String>(
                value: 'local',
                child: Text('📻 Mode Local (Télémetrie USB)'),
              ),
              const PopupMenuItem<String>(
                value: 'simulation',
                child: Text('💻 Lancer la Simulation LSA'),
              ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.analytics_outlined),
            tooltip: 'Analyse des vols',
            onPressed: () async {
              final result = await Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const AnalysisScreen()),
              );

              if (result != null && result is List) {
                _graphKey.currentState?.loadReviewData(result);
              }
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 4.0),
            child: ElevatedButton.icon(
              icon: const Icon(Icons.cloud_upload, size: 16),
              label: const Text("Fin du vol", style: TextStyle(fontSize: 12)),
              style: ElevatedButton.styleFrom(
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: () => _graphKey.currentState?.saveFlightData(),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.download_rounded, color: Colors.greenAccent),
            tooltip: 'Exporter en Excel (Local)',
            onPressed: () => _graphKey.currentState?.exportFlightDataToExcel(),
          ),
          IconButton(
            icon: const Icon(Icons.folder_open, color: Colors.orangeAccent),
            tooltip: 'Ouvrir un vol (Excel Local)',
            onPressed: () async {
              FilePickerResult? result = await FilePicker.pickFiles(
                type: FileType.custom,
                allowedExtensions: ['xlsx'],
                withData: true,
              );

              if (result != null && result.files.single.bytes != null) {
                try {
                  List<Map<String, dynamic>> data = ExcelService().importFromExcel(result.files.single.bytes!);
                  if (data.isNotEmpty) {
                    _graphKey.currentState?.loadReviewData(data);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Fichier Excel chargé (${data.length} points)', style: const TextStyle(color: Colors.white)), backgroundColor: Colors.green),
                      );
                    }
                  } else {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Fichier vide ou format non reconnu.', style: TextStyle(color: Colors.white)), backgroundColor: Colors.orange),
                      );
                    }
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Erreur Excel: $e', style: const TextStyle(color: Colors.white)), backgroundColor: Colors.red),
                    );
                  }
                }
              }
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _handleRefresh,
            tooltip: 'Rafraîchir l\'affichage',
          ),
          IconButton(
            icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
            onPressed: _handleDelete,
            tooltip: 'Supprimer les données Cloud',
          ),
        ],
      ),
      body: Column(
        children: [
          if (!isLandscape) // Cacher le texte en paysage pour gagner de la place
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6.0),
              child: Text(
                'Données de vol',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFC7D5E0),
                  letterSpacing: 1.1,
                ),
              ),
            ),
          Expanded(
            child: GraphWidget(key: _graphKey),
          ),
        ],
      ),
    );
  }
}
