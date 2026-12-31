import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/theme.dart';

const _addisCenter = LatLng(9.03, 38.75);

/// Lets customers and restaurants save precise delivery endpoints.
class FoodLocationPickerDialog extends StatefulWidget {
  const FoodLocationPickerDialog({super.key, this.initialPoint});

  final LatLng? initialPoint;

  @override
  State<FoodLocationPickerDialog> createState() =>
      _FoodLocationPickerDialogState();
}

class _FoodLocationPickerDialogState extends State<FoodLocationPickerDialog> {
  final _mapController = MapController();
  LatLng? _point;

  bool get _inDeliveryArea =>
      _point != null &&
      _point!.latitude >= 8.83 &&
      _point!.latitude <= 9.15 &&
      _point!.longitude >= 38.62 &&
      _point!.longitude <= 39.0;

  void _zoom(double amount) {
    try {
      final camera = _mapController.camera;
      _mapController.move(
        camera.center,
        (camera.zoom + amount).clamp(10.0, 19.0),
      );
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _point = widget.initialPoint;
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: MaekelColors.panel,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Choose location',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const Text('Tap the map to place the pin, then confirm.'),
              const SizedBox(height: 10),
              SizedBox(
                height: 320,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Stack(
                    children: [
                      FlutterMap(
                        mapController: _mapController,
                        options: MapOptions(
                          initialCenter: _point ?? _addisCenter,
                          initialZoom: _point == null ? 12 : 15,
                          minZoom: 10,
                          maxZoom: 19,
                          onTap: (_, point) => setState(() => _point = point),
                        ),
                        children: [
                          TileLayer(
                            urlTemplate: const String.fromEnvironment(
                              'RIDE_TILE_URL',
                              defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            ),
                            userAgentPackageName: 'et.maekel.maekel',
                          ),
                          if (_point case final point?)
                            MarkerLayer(
                              markers: [
                                Marker(
                                  point: point,
                                  width: 44,
                                  height: 52,
                                  child: const Icon(
                                    Icons.location_pin,
                                    size: 42,
                                    color: MaekelColors.food,
                                  ),
                                ),
                              ],
                            ),
                          SimpleAttributionWidget(
                            source: const Text('OSM'),
                            onTap: () => launchUrl(
                              Uri.parse(
                                'https://www.openstreetmap.org/copyright',
                              ),
                            ),
                          ),
                        ],
                      ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Material(
                          color: MaekelColors.panel,
                          borderRadius: BorderRadius.circular(12),
                          child: Column(
                            children: [
                              IconButton(
                                tooltip: 'Zoom in',
                                onPressed: () => _zoom(1),
                                icon: const Icon(Icons.add),
                              ),
                              IconButton(
                                tooltip: 'Zoom out',
                                onPressed: () => _zoom(-1),
                                icon: const Icon(Icons.remove),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_point case final point?) ...[
                const SizedBox(height: 8),
                Text(
                  '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (!_inDeliveryArea)
                  const Text(
                    'Choose a location within the Addis Ababa delivery area.',
                    style: TextStyle(color: MaekelColors.danger),
                  ),
              ],
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: !_inDeliveryArea
                        ? null
                        : () => Navigator.pop(context, _point),
                    child: const Text('Use this location'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
