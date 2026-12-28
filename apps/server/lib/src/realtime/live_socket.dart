import 'dart:async';

import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../auth/sessions.dart';
import '../devices/devices.dart';
import '../http/json.dart';
import '../http/middleware.dart';
import '../logging.dart';
import 'device_hub.dart';
import 'live_streams.dart';

final _log = Logger('realtime.live');

/// Maior mensagem aceita do painel: um `live.input` com texto de
/// [maxRemoteTextLength] caracteres cabe com folga.
const _maxPanelMessageChars = 8 * 1024;

/// `GET /ws/live/<id>`: controle ao vivo de uma TV.
///
/// O servidor manda cada quadro como mensagem binária (JPEG). O painel
/// confirma cada quadro mostrado com `live.ack` e manda toques, teclas,
/// texto e rolagem com `live.input` (payload `RemoteInput`), que viram
/// `cmd.input` para a TV. Entradas ficam fora de qualquer log: o texto pode
/// ser uma senha.
class LiveSocket {
  LiveSocket({
    required SessionStore sessions,
    required DeviceStore devices,
    required DeviceHub hub,
    required LiveStreams live,
  }) : _sessions = sessions,
       _devices = devices,
       _hub = hub,
       _live = live;

  final SessionStore _sessions;
  final DeviceStore _devices;
  final DeviceHub _hub;
  final LiveStreams _live;

  FutureOr<Response> handle(Request request, String id) {
    // Como no /ws/admin: só o navegador, na mesma origem (contra CSWSH).
    final origin = request.headers['origin'];
    if (origin == null || !isSameOrigin(origin, request)) {
      throw const ApiException(
        403,
        'forbidden_origin',
        'Requisição recusada: origem diferente do servidor.',
      );
    }
    final token = SessionStore.tokenOf(request);
    final valid = token != null && _sessions.findAdmin(token) != null;
    final exists = _devices.find(id) != null;
    return webSocketHandler((WebSocketChannel channel, String? protocol) {
      if (!valid) {
        channel.sink.close(WsCloseCodes.unauthorized, 'unauthorized');
        return;
      }
      if (!exists) {
        channel.sink.close(WsCloseCodes.notFound, 'not found');
        return;
      }
      _onConnection(channel, id);
    }, pingInterval: heartbeatInterval)(request);
  }

  void _onConnection(WebSocketChannel channel, String id) {
    _log.info(LogEvent('controle ao vivo conectado', {'deviceId': id}));
    final viewer = _live.watch(id, channel.sink.add);
    channel.stream.listen(
      (data) {
        if (data is! String || data.length > _maxPanelMessageChars) return;
        final Envelope envelope;
        try {
          envelope = Envelope.decode(data);
        } on ProtocolException {
          return;
        }
        switch (envelope.type) {
          case MessageTypes.liveAck:
            _live.ack(viewer);
          case MessageTypes.liveInput:
            _onInput(channel, id, envelope);
        }
      },
      onError: (Object _) {},
      onDone: () {
        _live.unwatch(viewer);
        _log.info(LogEvent('controle ao vivo desconectado', {'deviceId': id}));
      },
      cancelOnError: false,
    );
  }

  void _onInput(WebSocketChannel channel, String id, Envelope envelope) {
    final RemoteInput input;
    try {
      input = RemoteInput.fromJson(envelope.payload);
    } on ProtocolException {
      return _inputError(channel, id, 'bad_request', 'Entrada inválida.');
    }
    final sent = _hub.send(
      id,
      Envelope.create(MessageTypes.cmdInput, payload: input.toJson()),
    );
    if (!sent) {
      return _inputError(channel, id, 'device_offline', 'A TV está offline.');
    }
    _live.poke(id);
  }

  void _inputError(
    WebSocketChannel channel,
    String id,
    String code,
    String message,
  ) => channel.sink.add(
    Envelope.create(
      MessageTypes.deviceInputError,
      payload: {'deviceId': id, 'code': code, 'message': message},
    ).encode(),
  );
}
