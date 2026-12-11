import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../providers/events_providers.dart';

Future<String?> askEventReason(
  BuildContext context, {
  required String title,
  required String action,
  int maxLength = 500,
}) => showDialog<String>(
  context: context,
  builder: (context) =>
      _EventReasonDialog(title: title, action: action, maxLength: maxLength),
);

class _EventReasonDialog extends StatefulWidget {
  const _EventReasonDialog({
    required this.title,
    required this.action,
    required this.maxLength,
  });

  final String title;
  final String action;
  final int maxLength;

  @override
  State<_EventReasonDialog> createState() => _EventReasonDialogState();
}

class _EventReasonDialogState extends State<_EventReasonDialog> {
  String _reason = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        autofocus: true,
        maxLines: 3,
        maxLength: widget.maxLength,
        decoration: InputDecoration(labelText: l10n.eventsReason),
        onChanged: (value) => setState(() => _reason = value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _reason.isEmpty
              ? null
              : () => Navigator.pop(context, _reason),
          child: Text(widget.action),
        ),
      ],
    );
  }
}

String eventScreenshotContentType(XFile file) {
  final mime = file.mimeType;
  if (mime != null && mime.startsWith('image/')) return mime;
  final ext = file.name.split('.').last.toLowerCase();
  return switch (ext) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    'gif' => 'image/gif',
    _ => 'image/jpeg',
  };
}

Future<void> showEventScreenshot(
  BuildContext context,
  WidgetRef ref,
  String id,
) {
  final image = ref.read(eventsRepositoryProvider).getScreenshot(id);
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: FutureBuilder<Uint8List>(
        future: image,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Text('${snapshot.error}'),
            );
          }
          if (!snapshot.hasData) {
            return const SizedBox(
              height: 180,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return InteractiveViewer(
            child: Image.memory(
              snapshot.data!,
              errorBuilder: (_, _, _) => const Padding(
                padding: EdgeInsets.all(20),
                child: Icon(Icons.broken_image_outlined),
              ),
            ),
          );
        },
      ),
    ),
  );
}
