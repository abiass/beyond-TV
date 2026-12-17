import 'dart:async';
import 'dart:ui' as ui;

import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../api/api_client.dart';
import '../auth/auth_controller.dart';
import '../realtime/admin_events.dart';
import '../realtime/live_connection.dart';
import '../router.dart';
import 'devices_controller.dart';

/// Transforma os bytes de um quadro (JPEG) em imagem. Os testes trocam.
typedef LiveFrameDecoder = Future<ui.Image> Function(Uint8List bytes);

Future<ui.Image> _decodeFrame(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

final liveFrameDecoderProvider =
    Provider<LiveFrameDecoder>((ref) => _decodeFrame);

/// Junta as letras digitadas antes de enviar, para não mandar uma
/// requisição por tecla.
const liveTypingBatch = Duration(milliseconds: 120);

/// Controle ao vivo: a tela da TV atualizando sozinha, com clique, teclado
/// e roda do mouse levados para o site aberto na TV.
class LiveControlPage extends ConsumerStatefulWidget {
  const LiveControlPage({required this.id, super.key});

  final String id;

  @override
  ConsumerState<LiveControlPage> createState() => _LiveControlPageState();
}

class _LiveControlPageState extends ConsumerState<LiveControlPage> {
  final _focus = FocusNode(debugLabel: 'controle ao vivo');
  StreamSubscription<Envelope>? _sub;
  LiveConnection? _live;
  Timer? _startTimer;
  Timer? _typingTimer;
  Timer? _scrollTimer;
  Timer? _noticeTimer;
  ui.Image? _image;
  String? _status = 'Conectando à TV…';
  String? _notice;
  bool _disposed = false;

  /// Um quadro está sendo decodificado; o que chegar enquanto isso espera
  /// em [_nextFrame] (só o mais novo).
  bool _decoding = false;
  Uint8List? _nextFrame;

  final _typed = StringBuffer();
  double _scrollDy = 0;
  Offset _scrollAt = const Offset(0.5, 0.5);
  Future<void> _queue = Future.value();

  String get _id => widget.id;
  ApiClient get _api => ref.read(apiClientProvider);

  @override
  void initState() {
    super.initState();
    _sub = ref.read(adminEventsProvider).events.listen(_onEvent);
    _live = LiveConnection(
      uri: liveSocketUri(_api.baseUri, _id),
      connector: ref.read(adminSocketConnectorProvider),
      onFrame: _onFrame,
      onMessage: _onEvent,
      onState: _onLiveState,
      onUnauthorized: () => ref.read(authProvider.notifier).sessionExpired(),
    )..start();
    unawaited(_start());
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _live?.dispose();
    _startTimer?.cancel();
    _typingTimer?.cancel();
    _scrollTimer?.cancel();
    _noticeTimer?.cancel();
    _image?.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Registra a abertura na auditoria (quem controlou qual TV). Os quadros
  /// vêm pelo canal ao vivo, independente disto.
  Future<void> _start() async {
    try {
      await _api.startLiveControl(_id);
    } on ApiException catch (e) {
      if (_disposed) return;
      if (_image == null) setState(() => _status = e.message);
      _startTimer = Timer(const Duration(seconds: 3), () {
        if (!_disposed) unawaited(_start());
      });
    }
  }

  void _onLiveState(LiveConnectionState state) {
    if (_disposed) return;
    switch (state) {
      case LiveConnectionState.notFound:
        setState(() => _status = 'Esta TV não existe mais.');
      case LiveConnectionState.connecting:
        if (_image == null) setState(() => _status = 'Conectando à TV…');
      case LiveConnectionState.open:
        break;
    }
  }

  void _onFrame(Uint8List bytes) {
    if (_disposed) return;
    if (_decoding) {
      // Fica só com o mais novo: o intermediário já está velho.
      _nextFrame = bytes;
      return;
    }
    unawaited(_show(bytes));
  }

  Future<void> _show(Uint8List bytes) async {
    _decoding = true;
    ui.Image? image;
    try {
      image = await ref.read(liveFrameDecoderProvider)(bytes);
    } on Object {
      image = null; // Quadro corrompido: segue para o próximo.
    }
    if (_disposed) {
      image?.dispose();
      return;
    }
    if (image != null) {
      final old = _image;
      setState(() {
        _image = image;
        _status = null;
      });
      // Libera o quadro anterior e confirma este só depois de desenhado.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        old?.dispose();
        _live?.ack();
      });
    } else {
      _live?.ack();
    }
    _decoding = false;
    final next = _nextFrame;
    _nextFrame = null;
    if (next != null) unawaited(_show(next));
  }

  void _onEvent(Envelope event) {
    if (_disposed) return;
    final deviceId = event.payload['deviceId'];
    if (deviceId != _id) return;
    if (event.type == MessageTypes.deviceInputError) {
      _showNotice('${event.payload['message'] ?? 'A TV não executou.'}');
    }
  }

  void _showNotice(String message) {
    if (_disposed) return;
    _noticeTimer?.cancel();
    setState(() => _notice = message);
    _noticeTimer = Timer(const Duration(seconds: 5), () {
      if (!_disposed) setState(() => _notice = null);
    });
  }

  /// Envia em ordem: pelo canal ao vivo quando aberto; senão, pela API.
  void _send(RemoteInput input) {
    _queue = _queue.then((_) async {
      if (_live?.sendInput(input) ?? false) return;
      try {
        await _api.sendRemoteInput(_id, input);
      } on ApiException catch (e) {
        _showNotice(e.message);
      }
    });
  }

  void _flushTyped() {
    _typingTimer?.cancel();
    if (_typed.isEmpty) return;
    final text = _typed.toString();
    _typed.clear();
    for (var i = 0; i < text.length; i += maxRemoteTextLength) {
      final end = i + maxRemoteTextLength;
      _send(RemoteInput.text(text.substring(i, end.clamp(0, text.length))));
    }
  }

  void _type(String text) {
    _typed.write(text);
    _typingTimer?.cancel();
    _typingTimer = Timer(liveTypingBatch, _flushTyped);
  }

  void _key(String key) {
    _flushTyped();
    _send(RemoteInput.key(key));
  }

  static final _keys = <LogicalKeyboardKey, String>{
    LogicalKeyboardKey.enter: RemoteKeys.enter,
    LogicalKeyboardKey.numpadEnter: RemoteKeys.enter,
    LogicalKeyboardKey.tab: RemoteKeys.tab,
    LogicalKeyboardKey.backspace: RemoteKeys.backspace,
    LogicalKeyboardKey.delete: RemoteKeys.delete,
    LogicalKeyboardKey.escape: RemoteKeys.escape,
    LogicalKeyboardKey.arrowUp: RemoteKeys.up,
    LogicalKeyboardKey.arrowDown: RemoteKeys.down,
    LogicalKeyboardKey.arrowLeft: RemoteKeys.left,
    LogicalKeyboardKey.arrowRight: RemoteKeys.right,
    LogicalKeyboardKey.pageUp: RemoteKeys.pageUp,
    LogicalKeyboardKey.pageDown: RemoteKeys.pageDown,
    LogicalKeyboardKey.home: RemoteKeys.home,
    LogicalKeyboardKey.end: RemoteKeys.end,
  };

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final shortcut = keyboard.isControlPressed || keyboard.isMetaPressed;
    if (shortcut && event.logicalKey == LogicalKeyboardKey.keyV) {
      unawaited(_paste());
      return KeyEventResult.handled;
    }
    final key = _keys[event.logicalKey];
    if (key != null) {
      _key(
        key == RemoteKeys.tab && keyboard.isShiftPressed
            ? RemoteKeys.shiftTab
            : key,
      );
      return KeyEventResult.handled;
    }
    final char = event.character;
    if (!shortcut && char != null && char.isNotEmpty && !_isControl(char)) {
      _type(char);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static bool _isControl(String char) =>
      char.runes.every((r) => r < 0x20 || r == 0x7f);

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) _type(text);
  }

  void _tap(Offset fraction) {
    _focus.requestFocus();
    _flushTyped();
    _send(RemoteInput.tap(fraction.dx, fraction.dy));
  }

  void _scroll(Offset fraction, double screens) {
    _scrollAt = fraction;
    _scrollDy += screens;
    _scrollTimer ??= Timer(const Duration(milliseconds: 100), () {
      _scrollTimer = null;
      final dy = _scrollDy.clamp(-5.0, 5.0);
      _scrollDy = 0;
      if (dy.abs() < 0.01) return;
      _send(RemoteInput.scroll(dy, x: _scrollAt.dx, y: _scrollAt.dy));
    });
  }

  @override
  Widget build(BuildContext context) {
    // Mantém o canal ao vivo aberto enquanto a página existe.
    ref.watch(adminEventsProvider);
    final device =
        ref.watch(devicesProvider).value?.where((d) => d.id == _id).firstOrNull;
    final image = _image;
    final offline = device != null && !device.online;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Voltar',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go(Routes.device(_id)),
        ),
        title: Text('Controlar ${device?.name ?? 'TV'}'),
        actions: [
          IconButton(
            tooltip: 'Página anterior do site',
            icon: const Icon(Icons.undo),
            onPressed: () => _key(RemoteKeys.back),
          ),
          IconButton(
            tooltip: 'Recarregar o site',
            icon: const Icon(Icons.refresh),
            onPressed: () async {
              try {
                await _api.sendCommand(_id, DeviceCommands.reload);
              } on ApiException catch (e) {
                _showNotice(e.message);
              }
            },
          ),
          IconButton(
            tooltip: 'Rolar para cima',
            icon: const Icon(Icons.keyboard_arrow_up),
            onPressed: () => _send(const RemoteInput.scroll(-0.5)),
          ),
          IconButton(
            tooltip: 'Rolar para baixo',
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: () => _send(const RemoteInput.scroll(0.5)),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Center(
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: LayoutBuilder(
                      builder: (context, box) {
                        Offset fraction(Offset local) => Offset(
                              (local.dx / box.maxWidth).clamp(0.0, 1.0),
                              (local.dy / box.maxHeight).clamp(0.0, 1.0),
                            );
                        return Listener(
                          onPointerSignal: (signal) {
                            if (signal is PointerScrollEvent) {
                              _scroll(
                                fraction(signal.localPosition),
                                signal.scrollDelta.dy / box.maxHeight,
                              );
                            }
                          },
                          child: GestureDetector(
                            onTapUp: (details) =>
                                _tap(fraction(details.localPosition)),
                            child: MouseRegion(
                              cursor: SystemMouseCursors.precise,
                              child: ColoredBox(
                                color: Colors.black,
                                child: image == null
                                    ? const Center(
                                        child: CircularProgressIndicator(),
                                      )
                                    : RawImage(
                                        key: const ValueKey('tela-da-tv'),
                                        image: image,
                                        fit: BoxFit.fill,
                                      ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                children: [
                  if (_notice != null || _status != null || offline)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _notice ??
                            (offline ? 'A TV está offline.' : _status!),
                        style: TextStyle(
                          color: _notice != null
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  Text(
                    'Clique na imagem para tocar na TV e digite com o teclado '
                    'do PC (Ctrl+V cola). A roda do mouse rola a página. '
                    'Só funciona quando a TV está exibindo um site.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
