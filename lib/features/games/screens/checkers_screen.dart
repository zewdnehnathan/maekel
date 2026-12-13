import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../../../app/theme.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/widgets/futuristic_backdrop.dart';
import '../../../core/widgets/glass_panel.dart';
import '../../../core/widgets/maekel_app_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../components/checkers_board.dart';
import '../models/checkers_match.dart';
import '../providers/games_providers.dart';

class CheckersScreen extends ConsumerStatefulWidget {
  const CheckersScreen({super.key, this.matchId});

  final String? matchId;

  @override
  ConsumerState<CheckersScreen> createState() => _CheckersScreenState();
}

class _CheckersScreenState extends ConsumerState<CheckersScreen> {
  final _phone = TextEditingController();
  final _form = GlobalKey<FormState>();
  Timer? _poll;
  List<CheckersMatch>? _matches;
  CheckersMatch? _match;
  int? _selected;
  Object? _loadError;
  bool _refreshing = false;
  bool _updating = false;
  int _updateCount = 0;

  AppLocalizations get _l10n => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if ((lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
          ModalRoute.of(context)?.isCurrent == true &&
          _match?.status != CheckersStatus.finished &&
          _match?.status != CheckersStatus.declined &&
          (_loadError is! ApiException ||
              (_loadError as ApiException).statusCode != 404)) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _phone.dispose();
    super.dispose();
  }

  void _setMatch(CheckersMatch match) {
    if (match.version != _match?.version) {
      _selected = match.isMyTurn ? match.forcedFrom : null;
    }
    _match = match;
  }

  Future<void> _refresh() async {
    if (_refreshing || _updating) return;
    _refreshing = true;
    final updateCount = _updateCount;
    final api = ref.read(gamesApiProvider);
    final id = widget.matchId;
    try {
      if (id == null) {
        final matches = await api.fetchCheckersMatches();
        if (!mounted || updateCount != _updateCount) return;
        setState(() {
          _matches = matches;
          _loadError = null;
        });
      } else {
        final match = await api.fetchCheckersMatch(id);
        if (!mounted || updateCount != _updateCount) return;
        setState(() {
          _setMatch(match);
          _loadError = null;
        });
      }
    } catch (error) {
      if (mounted && updateCount == _updateCount) {
        setState(() => _loadError = error);
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _update(Future<CheckersMatch> Function() action) async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _updateCount++;
    });
    CheckersMatch? invited;
    try {
      final match = await action();
      if (!mounted) return;
      setState(() {
        _loadError = null;
        if (widget.matchId != null) _setMatch(match);
      });
      if (widget.matchId == null) {
        _phone.clear();
        invited = match;
      }
    } catch (error) {
      if (!mounted) return;
      final code = error is ApiException ? error.code : null;
      final message = switch (code) {
        'invalid_phone' => _l10n.checkersInvalidPhone,
        'checkers_self_invite' => _l10n.checkersSelfInvite,
        'checkers_match_changed' ||
        'checkers_wait_turn' ||
        'checkers_illegal_move' => _l10n.checkersMatchChanged,
        _ => _l10n.checkersUpdateFailed,
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _updating = false);
    }
    if (!mounted) return;
    if (invited != null) {
      await _openMatch(invited);
    } else {
      await _refresh();
    }
  }

  Future<void> _openMatch(CheckersMatch match) async {
    await context.push('${AppRoutes.checkers}/${match.id}');
    if (mounted) await _refresh();
  }

  void _invite() {
    if (_updating || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final phone = _phone.text.trim();
    unawaited(
      _update(() => ref.read(gamesApiProvider).inviteCheckersPlayer(phone)),
    );
  }

  void _onSquare(CheckersMatch match, int square) {
    final selected = _selected;
    if (selected != null &&
        match.legalMoves.contains((from: selected, to: square))) {
      unawaited(
        _update(
          () => ref.read(gamesApiProvider).playCheckersMove(match, (
            from: selected,
            to: square,
          )),
        ),
      );
    } else if (match.legalMoves.any((move) => move.from == square)) {
      setState(() => _selected = square);
    }
  }

  String _status(CheckersMatch match) => switch (match.status) {
    CheckersStatus.pending =>
      match.isIncoming
          ? _l10n.checkersInvitationReceived
          : _l10n.checkersWaiting,
    CheckersStatus.active =>
      !match.isMyTurn
          ? _l10n.checkersOpponentTurn
          : match.forcedFrom != null
          ? _l10n.checkersContinueCapture
          : _l10n.checkersYourTurn,
    CheckersStatus.declined => _l10n.checkersDeclined,
    CheckersStatus.finished =>
      match.result == 'draw'
          ? _l10n.checkersDraw
          : match.result == match.side
          ? _l10n.checkersWin
          : _l10n.checkersLoss,
  };

  List<Widget> _lobby() {
    final matches = _matches;
    return [
      GlassPanel(
        accent: MaekelColors.games,
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _phone,
                decoration: InputDecoration(
                  labelText: _l10n.checkersPhone,
                  hintText: '+251 9XX XXX XXX',
                  prefixIcon: const Icon(Icons.phone_outlined),
                ),
                keyboardType: TextInputType.phone,
                textDirection: TextDirection.ltr,
                textInputAction: TextInputAction.send,
                enabled: !_updating,
                validator: (value) {
                  final phone = value?.trim() ?? '';
                  return phone.length <= 40 &&
                          RegExp(r'^\+?[0-9\s().-]+$').hasMatch(phone) &&
                          phone.replaceAll(RegExp(r'\D'), '').length >= 9
                      ? null
                      : _l10n.checkersInvalidPhone;
                },
                onFieldSubmitted: (_) => _invite(),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _updating ? null : _invite,
                icon: const Icon(Icons.person_add_alt_1_rounded),
                label: Text(_l10n.checkersInvite),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 24),
      Text(
        _l10n.checkersMatches,
        style: Theme.of(context).textTheme.titleLarge,
      ),
      if (matches == null && _loadError == null)
        const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      if (matches != null && matches.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_l10n.checkersNoMatches),
        ),
      for (final match in matches ?? const <CheckersMatch>[])
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            match.isIncoming
                ? Icons.mail_outline_rounded
                : Icons.grid_on_rounded,
            color: MaekelColors.games,
          ),
          title: Text(_l10n.checkersOpponent(match.opponentPhoneTail)),
          subtitle: Text(_status(match)),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _updating ? null : () => _openMatch(match),
        ),
    ];
  }

  List<Widget> _matchContent(CheckersMatch match) {
    final playing =
        match.status == CheckersStatus.active ||
        match.status == CheckersStatus.finished;
    return [
      GlassPanel(
        accent: MaekelColors.games,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_l10n.checkersOpponent(match.opponentPhoneTail)),
            const SizedBox(height: 4),
            Semantics(
              liveRegion: true,
              child: Text(
                _status(match),
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (playing) ...[
              const SizedBox(height: 4),
              Text(
                _l10n.checkersYourColor(
                  match.side == 1 ? _l10n.checkersRed : _l10n.checkersIvory,
                ),
              ),
            ],
            if (match.isIncoming) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: _updating ? null : () => _respond(match, true),
                    child: Text(_l10n.checkersAccept),
                  ),
                  OutlinedButton(
                    onPressed: _updating ? null : () => _respond(match, false),
                    child: Text(_l10n.checkersDecline),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      if (playing) ...[
        const SizedBox(height: 16),
        CheckersBoard(
          match: match,
          selected: _selected,
          onSquare: match.isMyTurn && !_updating
              ? (square) => _onSquare(match, square)
              : null,
        ),
        if (match.status == CheckersStatus.active) ...[
          const SizedBox(height: 12),
          Text(
            _l10n.checkersRules,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    ];
  }

  void _respond(CheckersMatch match, bool accept) {
    unawaited(
      _update(
        () => ref
            .read(gamesApiProvider)
            .respondToCheckersInvite(match.id, accept),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final match = _match;
    final error = _loadError;
    return Scaffold(
      appBar: MaekelAppBar(title: _l10n.checkersTitle),
      body: FuturisticBackdrop(
        child: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: [
                  if (_updating) const LinearProgressIndicator(),
                  if (error != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        error is ApiException && error.statusCode == 404
                            ? _l10n.checkersMatchUnavailable
                            : _l10n.checkersLoadFailed,
                      ),
                      trailing: TextButton(
                        onPressed: _refresh,
                        child: Text(_l10n.retry),
                      ),
                    ),
                  if (widget.matchId == null)
                    ..._lobby()
                  else if (match != null)
                    ..._matchContent(match)
                  else if (error == null)
                    const Center(child: CircularProgressIndicator()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
