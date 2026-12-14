import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../services/api_ride_repository.dart';
import '../services/ride_repository.dart';

Future<void> showRideSafetyReport(
  BuildContext context,
  RideRepository repository,
  String tripId,
) async {
  final l10n = AppLocalizations.of(context)!;
  final reasons = {
    'unsafe_driving': l10n.rideUnsafeDriving,
    'harassment': l10n.rideHarassment,
    'rude_behavior': l10n.rideRudeBehavior,
    'vehicle_issue': l10n.rideVehicleIssue,
    'other': l10n.rideOtherSafetyIssue,
  };
  var reason = reasons.keys.first;
  var note = '';
  var urgent = false;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        scrollable: true,
        title: Text(l10n.rideSafetyReport),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: reason,
              isExpanded: true,
              items: [
                for (final entry in reasons.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: (value) {
                if (value != null) reason = value;
              },
            ),
            TextField(
              maxLength: 500,
              maxLines: 3,
              onChanged: (value) => note = value,
              decoration: InputDecoration(labelText: l10n.details),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: urgent,
              onChanged: (value) => setState(() => urgent = value ?? false),
              title: Text(l10n.rideUrgentReport),
            ),
            if (urgent) Text(l10n.rideSafetyEmergency),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.submit),
          ),
        ],
      ),
    ),
  );
  if (confirmed != true || !context.mounted) return;
  try {
    await repository.reportMisconduct(
      tripId: tripId,
      reason: reason,
      note: note.trim(),
      urgent: urgent,
    );
    if (context.mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.rideReportReceived)));
  } catch (error) {
    if (context.mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
  }
}

Future<void> showRideChat(
  BuildContext context,
  ApiRideRepository repository,
  String tripId,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => _RideChat(repository, tripId),
  );
}

class _RideChat extends StatefulWidget {
  const _RideChat(this.repository, this.tripId);
  final ApiRideRepository repository;
  final String tripId;

  @override
  State<_RideChat> createState() => _RideChatState();
}

class _RideChatState extends State<_RideChat> {
  final _message = TextEditingController();
  List<Map<String, dynamic>> _messages = const [];
  Timer? _timer;
  bool _fetching = false;
  bool _sending = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_load()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _message.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_fetching) return;
    _fetching = true;
    try {
      final messages = await widget.repository.getMessages(widget.tripId);
      if (mounted)
        setState(() {
          _messages = messages;
          _error = null;
        });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      _fetching = false;
    }
  }

  Future<void> _send() async {
    final text = _message.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.repository.sendMessage(widget.tripId, text);
      if (!mounted) return;
      _message.clear();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(l10n.rideSecureChat),
      content: SizedBox(
        width: 400,
        height: 270,
        child: Column(
          children: [
            Expanded(
              child: ListView.builder(
                reverse: true,
                itemCount: _messages.length,
                itemBuilder: (context, index) {
                  final message = _messages[_messages.length - 1 - index];
                  return Align(
                    alignment: message['mine'] == true
                        ? AlignmentDirectional.centerEnd
                        : AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text(message['body'] as String),
                    ),
                  );
                },
              ),
            ),
            if (_error != null) Text('$_error'),
            TextField(
              controller: _message,
              maxLength: 500,
              enabled: !_sending,
              onSubmitted: (_) => _send(),
              decoration: InputDecoration(labelText: l10n.rideWriteMessage),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _sending ? null : _send,
          child: Text(l10n.rideSendMessage),
        ),
      ],
    );
  }
}
