import 'dart:async';
import 'dart:typed_data';

import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'admin_events.dart';

/// Endereço do `WS /ws/live/<id>` a partir da origem HTTP do servidor.
Uri liveSocketUri(Uri base, String deviceId) =>
    adminSocketUri(base).replace(path: WsPaths.liveOf(deviceId));

/// Situação do canal do controle ao vivo.
enum LiveConnectionState {
  connecting,
  open,

  /// A TV não existe mais: não adianta tentar de novo.
  notFound,
}

/// Canal do controle ao vivo de uma TV: recebe os quadros (JPEG, em
/// binário), confirma cada um com `live.ack` e leva as entradas com
/// `live.input`. Reconecta sozinho.
class LiveConnection {
  LiveConnection({
    required Uri uri,
    required AdminSocketConnector connector,
    required void Function(Uint8List frame) onFrame,
    required void Function(Envelope message) onMessage,
    required void Function(LiveConnectionState state) onState,
    required void Function() onUnauthorized,
  })  : _uri = uri,
        _connector = connector,
        _onFrame = onFrame,
        _onMessage = onMessage,
        _onState = onState,
        _onUnauthorized = onUnauthorized;

  final Uri _uri;
  final AdminSocketConnector _connector;
  final void Function(Uint8List frame) _onFrame;
  final void Function(Envelope message) _onMessage;
  final void Function(LiveConnectionState state) _onState;
  final void Function() _onUnauthorized;

  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _subscription;
  Timer? _retryTimer;
  int _attempt = 0;
  bool _stopped = false;

  /// Se as mensagens vão chegar ao servidor agora.
  bool get isOpen => _channel != null;

  void start() {
    if (_stopped || _channel != null || _retryTimer != null) return;
    unawaited(_connect());
  }

  Future<void> _connect() async {
    _onState(LiveConnectionState.connecting);
    final WebSocketChannel channel;
    try {
      channel = _connector(_uri);
      await channel.ready;
    } on Object {
      _scheduleRetry();
      return;
    }
    if (_stopped) {
      unawaited(channel.sink.close());
      return;
    }
    _attempt = 0;
    _channel = channel;
    _onState(LiveConnectionState.open);
    _subscription = channel.stream.listen(
      (data) {
        if (data is List<int>) {
          _onFrame(data is Uint8List ? data : Uint8List.fromList(data));
        } else if (data is String) {
          try {
            _onMessage(Envelope.decode(data));
          } on ProtocolException {
            // Mensagem inválida: ignora.
          }
        }
      },
      onError: (Object _) {},
      onDone: () => _closed(channel.closeCode),
    );
  }

  void _closed(int? code) {
    _channel = null;
    _subscription = null;
    if (_stopped) return;
    if (code == WsCloseCodes.unauthorized) {
      _stopped = true;
      _onUnauthorized();
      return;
    }
    if (code == WsCloseCodes.notFound) {
      _stopped = true;
      _onState(LiveConnectionState.notFound);
      return;
    }
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_stopped) return;
    _onState(LiveConnectionState.connecting);
    final delay = AdminEvents.backoff(_attempt++);
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      unawaited(_connect());
    });
  }

  /// O quadro recebido já está na tela: o servidor pode mandar o próximo.
  void ack() => _send(Envelope.create(MessageTypes.liveAck));

  /// Envia [input] à TV. Devolve `false` se o canal não está aberto.
  bool sendInput(RemoteInput input) => _send(
        Envelope.create(MessageTypes.liveInput, payload: input.toJson()),
      );

  bool _send(Envelope envelope) {
    final channel = _channel;
    if (channel == null) return false;
    channel.sink.add(envelope.encode());
    return true;
  }

  void dispose() {
    _stopped = true;
    _retryTimer?.cancel();
    unawaited(_subscription?.cancel());
    unawaited(_channel?.sink.close());
    _channel = null;
  }
}
