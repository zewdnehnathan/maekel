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
  LatLng? _point;

  bool get _inDeliveryArea =>
      _point != null &&
      _point!.latitude >= 8.83 &&
      _point!.latitude <= 9.15 &&
      _point!.longitude >= 38.62 &&
      _point!.longitude <= 39.0;

  @override
  void initState() {
    super.initState();
    _point = widget.initialPoint;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: MaekelColors.panel,
      title: const Text('Choose location'),
      content: SizedBox(
        width: double.infinity,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Tap the map to place the pin, then confirm.'),
            const SizedBox(height: 10),
            SizedBox(
              height: 320,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: FlutterMap(
                  options: MapOptions(
                    initialCenter: _point ?? _addisCenter,
                    initialZoom: _point == null ? 12 : 15,
                    onTap: (_, point) => setState(() => _point = point),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: const String.fromEnvironment(
                        'RIDE_TILE_URL',
                        defaultValue:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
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
                      source: const Text('OpenStreetMap contributors'),
                      onTap: () => launchUrl(
                        Uri.parse('https://www.openstreetmap.org/copyright'),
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
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: !_inDeliveryArea
              ? null
              : () => Navigator.pop(context, _point),
          child: const Text('Use this location'),
        ),
      ],
    );
  }
}
