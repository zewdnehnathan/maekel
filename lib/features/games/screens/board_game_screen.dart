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
import '../components/multiplayer_board.dart';
import '../models/board_game_match.dart';
import '../models/chess_piece.dart';
import '../providers/games_providers.dart';

class BoardGameScreen extends ConsumerStatefulWidget {
  const BoardGameScreen({super.key, required this.game, this.matchId});

  final BoardGame game;
  final String? matchId;

  @override
  ConsumerState<BoardGameScreen> createState() => _BoardGameScreenState();
}

class _BoardGameScreenState extends ConsumerState<BoardGameScreen>
    with WidgetsBindingObserver {
  final _phone = TextEditingController();
  final _form = GlobalKey<FormState>();
  Timer? _poll;
  List<BoardGameMatch>? _matches;
  BoardGameMatch? _match;
  int? _selected;
  Object? _loadError;
  bool _refreshing = false;
  bool _updating = false;
  int _updateCount = 0;

  AppLocalizations get _l10n => AppLocalizations.of(context)!;
  bool get _isChess => widget.game == BoardGame.chess;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if ((lifecycle == null ||
              lifecycle == AppLifecycleState.resumed ||
              lifecycle == AppLifecycleState.inactive) &&
          ModalRoute.of(context)?.isCurrent == true &&
          _match?.status != BoardGameStatus.finished &&
          _match?.status != BoardGameStatus.declined &&
          (_loadError is! ApiException ||
              (_loadError as ApiException).statusCode != 404)) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == true)
      unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _phone.dispose();
    super.dispose();
  }

  void _setMatch(BoardGameMatch match) {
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
        final matches = await api.fetchBoardGameMatches(widget.game);
        if (!mounted || updateCount != _updateCount) return;
        setState(() {
          _matches = matches;
          _loadError = null;
        });
      } else {
        final match = await api.fetchBoardGameMatch(widget.game, id);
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

  Future<void> _update(Future<BoardGameMatch> Function() action) async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _updateCount++;
    });
    BoardGameMatch? invited;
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
      final prefix = widget.game.name;
      final message = switch (code) {
        'invalid_phone' => _l10n.boardGameInvalidPhone,
        _ when code == '${prefix}_self_invite' => _l10n.boardGameSelfInvite,
        _
            when code == '${prefix}_match_changed' ||
                code == '${prefix}_wait_turn' ||
                code == '${prefix}_illegal_move' =>
          _l10n.boardGameMatchChanged,
        _ => _l10n.boardGameUpdateFailed,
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

  Future<void> _openMatch(BoardGameMatch match) async {
    await context.push('${AppRoutes.games}/${widget.game.name}/${match.id}');
    if (mounted) await _refresh();
  }

  void _invite() {
    if (_updating || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final phone = _phone.text.trim();
    unawaited(
      _update(
        () => ref
            .read(gamesApiProvider)
            .inviteBoardGamePlayer(widget.game, phone),
      ),
    );
  }

  Future<void> _onSquare(BoardGameMatch match, int square) async {
    final moves = match.legalMoves.where(
      (move) => move.from == _selected && move.to == square,
    );
    if (moves.isNotEmpty) {
      final move = moves.first.promotion == null
          ? moves.first
          : await _choosePromotion(moves);
      if (mounted && move != null && _match?.version == match.version) {
        await _update(
          () => ref
              .read(gamesApiProvider)
              .playBoardGameMove(widget.game, match, move),
        );
      }
    } else if (match.legalMoves.any((move) => move.from == square)) {
      setState(() => _selected = square);
    }
  }

  Future<BoardGameMove?> _choosePromotion(Iterable<BoardGameMove> moves) {
    return showDialog<BoardGameMove>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(_l10n.chessPromotion),
        children: [
          for (final piece in [
            ChessPiece.queen,
            ChessPiece.rook,
            ChessPiece.bishop,
            ChessPiece.knight,
          ])
            for (final move in moves.where(
              (move) => move.promotion == piece.code,
            ))
              SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop(move),
                child: Text(piece.label(_l10n)),
              ),
        ],
      ),
    );
  }

  String _status(BoardGameMatch match) => switch (match.status) {
    BoardGameStatus.pending =>
      match.isIncoming
          ? _l10n.boardGameInvitationReceived
          : _l10n.boardGameWaiting,
    BoardGameStatus.active =>
      !match.isMyTurn
          ? _l10n.boardGameOpponentTurn
          : match.forcedFrom != null
          ? _l10n.checkersContinueCapture
          : _l10n.boardGameYourTurn,
    BoardGameStatus.declined => _l10n.boardGameDeclined,
    BoardGameStatus.finished =>
      match.result == 'draw'
          ? _l10n.boardGameDraw
          : match.result == match.side
          ? _l10n.boardGameWin
          : _l10n.boardGameLoss,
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
                  labelText: _l10n.boardGamePhone,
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
                      : _l10n.boardGameInvalidPhone;
                },
                onFieldSubmitted: (_) => _invite(),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _updating ? null : _invite,
                icon: const Icon(Icons.person_add_alt_1_rounded),
                label: Text(_l10n.boardGameInvite),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 24),
      Text(
        _l10n.boardGameMatches,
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
          child: Text(_l10n.boardGameNoMatches),
        ),
      for (final match in matches ?? const <BoardGameMatch>[])
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            match.isIncoming
                ? Icons.mail_outline_rounded
                : Icons.grid_on_rounded,
            color: MaekelColors.games,
          ),
          title: Text(_l10n.boardGameOpponent(match.opponentPhoneTail)),
          subtitle: Text(_status(match)),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _updating ? null : () => _openMatch(match),
        ),
    ];
  }

  List<Widget> _matchContent(BoardGameMatch match) {
    final playing =
        match.status == BoardGameStatus.active ||
        match.status == BoardGameStatus.finished;
    return [
      GlassPanel(
        accent: MaekelColors.games,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_l10n.boardGameOpponent(match.opponentPhoneTail)),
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
                _l10n.boardGameYourColor(
                  _isChess
                      ? (match.side == 1 ? _l10n.chessWhite : _l10n.chessBlack)
                      : (match.side == 1
                            ? _l10n.checkersRed
                            : _l10n.checkersIvory),
                ),
              ),
              if (match.status == BoardGameStatus.active && match.inCheck)
                Text(_l10n.chessCheck),
            ],
            if (match.isIncoming) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: _updating ? null : () => _respond(match, true),
                    child: Text(_l10n.boardGameAccept),
                  ),
                  OutlinedButton(
                    onPressed: _updating ? null : () => _respond(match, false),
                    child: Text(_l10n.boardGameDecline),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      if (playing) ...[
        const SizedBox(height: 16),
        MultiplayerBoard(
          game: widget.game,
          match: match,
          selected: _selected,
          onSquare: match.isMyTurn && !_updating
              ? (square) => _onSquare(match, square)
              : null,
        ),
        if (match.status == BoardGameStatus.active) ...[
          const SizedBox(height: 12),
          Text(
            _isChess ? _l10n.chessRules : _l10n.checkersRules,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    ];
  }

  void _respond(BoardGameMatch match, bool accept) {
    unawaited(
      _update(
        () => ref
            .read(gamesApiProvider)
            .respondToBoardGameInvite(widget.game, match.id, accept),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final match = _match;
    final error = _loadError;
    return Scaffold(
      appBar: MaekelAppBar(
        title: _isChess ? _l10n.chessTitle : _l10n.checkersTitle,
      ),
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
                            ? _l10n.boardGameMatchUnavailable
                            : _l10n.boardGameLoadFailed,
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
