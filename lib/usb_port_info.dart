class UsbPortInfo {
  final String id;
  final String name;
  final bool isConnectable;
  final String type; // 'serial', 'phone', 'storage', 'generic'

  UsbPortInfo({
    required this.id,
    required this.name,
    this.isConnectable = true,
    this.type = 'serial',
  });
}
