import 'dart:async';
import 'dart:typed_data';

import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:logging/logging.dart';

import '../logging.dart';
import 'device_hub.dart';
import 'screenshots.dart';

final _log = Logger('realtime.live');

/// Quem está assistindo a uma TV no controle ao vivo (uma aba do painel).
class LiveViewer {
  LiveViewer._(this.deviceId, this._send);

  final String deviceId;
  final void Function(Uint8List frame) _send;

  /// Quadros entregues que o painel ainda não confirmou com `live.ack`.
  int _unacked = 0;

  /// Número do último quadro entregue a este painel.
  int _seq = 0;

  bool get _ready => _unacked < LiveStreams.maxUnacked;

  void _deliver(Uint8List frame, int seq) {
    _unacked++;
    _seq = seq;
    _send(frame);
  }
}

/// Controle ao vivo: enquanto alguém assiste a uma TV, o servidor pede
/// quadros a ela sem esperar o painel e entrega cada um, em binário, a quem
/// está assistindo.
///
/// - Mantém [liveFramesInFlight] pedidos na TV: enquanto um quadro viaja,
///   ela já captura o seguinte.
/// - Pede com `skipIfUnchanged`: tela parada não é comprimida nem enviada, e
///   o intervalo entre pedidos sobe para [liveIdleInterval].
/// - Não pede mais quadros do que os painéis conseguem mostrar: cada um
///   confirma o quadro com `live.ack` e recebe no máximo [maxUnacked] sem
///   confirmar. Um painel lento (pela internet, por exemplo) recebe sempre
///   o quadro mais novo e pula os outros.
/// - Se a TV demora para responder, os quadros diminuem para
///   [liveFrameMinWidth].
class LiveStreams {
  LiveStreams({
    required DeviceHub hub,
    required ScreenshotStore screenshots,
    this.requestTimeout = const Duration(seconds: 3),
    this.retryDelay = const Duration(seconds: 1),
  }) : _hub = hub,
       _screenshots = screenshots;

  /// Quadros sem confirmação por painel antes de ele parar de receber.
  static const maxUnacked = 2;

  /// Resposta média acima disso: quadros menores.
  static const slowResponse = Duration(milliseconds: 700);

  /// Resposta média abaixo disso: volta ao tamanho normal.
  static const fastResponse = Duration(milliseconds: 300);

  final DeviceHub _hub;
  final ScreenshotStore _screenshots;

  /// Prazo da TV para responder a um pedido de quadro.
  final Duration requestTimeout;

  /// Espera antes de tentar de novo com a TV offline ou depois de um erro.
  final Duration retryDelay;

  final _streams = <String, _Stream>{};

  /// Pedidos de transmissões já encerradas: a resposta é descartada em vez
  /// de virar uma captura comum.
  final _orphans = <String>{};

  /// Relógio monotônico do ritmo dos pedidos (não depende do relógio do
  /// servidor, que os testes controlam).
  final _watch = Stopwatch()..start();

  Duration get _now => _watch.elapsed;

  /// TVs com alguém assistindo.
  Iterable<String> get watchedIds => _streams.keys;

  /// Começa a mandar quadros da TV [deviceId] para [send].
  LiveViewer watch(String deviceId, void Function(Uint8List frame) send) {
    final stream = _streams.putIfAbsent(deviceId, () => _Stream(deviceId));
    final viewer = LiveViewer._(deviceId, send);
    stream.viewers.add(viewer);
    // Quem chega precisa de um quadro completo, mesmo com a tela parada.
    stream.needKeyframe = true;
    stream.idle = false;
    _pump(stream);
    return viewer;
  }

  /// [viewer] fechou o controle. Sem ninguém assistindo, para de pedir.
  void unwatch(LiveViewer viewer) {
    final stream = _streams[viewer.deviceId];
    if (stream == null || !stream.viewers.remove(viewer)) return;
    if (stream.viewers.isNotEmpty) return;
    stream.timer?.cancel();
    if (_orphans.length > 100) _orphans.clear();
    _orphans.addAll(stream.inFlight.keys);
    _streams.remove(viewer.deviceId);
  }

  /// O painel mostrou um quadro: pode receber o próximo.
  void ack(LiveViewer viewer) {
    final stream = _streams[viewer.deviceId];
    if (stream == null || !stream.viewers.contains(viewer)) return;
    if (viewer._unacked > 0) viewer._unacked--;
    final last = stream.lastFrame;
    if (last != null && viewer._seq < stream.seq && viewer._ready) {
      // Perdeu quadros por estar ocupado: recebe o mais novo.
      viewer._deliver(last, stream.seq);
    }
    _pump(stream);
  }

  /// Chegou uma entrada para a TV: a tela vai mudar, então sai do ritmo de
  /// tela parada.
  void poke(String deviceId) {
    final stream = _streams[deviceId];
    if (stream == null) return;
    stream.idle = false;
    _pump(stream);
  }

  /// Quadro [bytes] da TV para o pedido [requestId]. Devolve `true` se o
  /// pedido era do controle ao vivo (aí não vira uma captura comum).
  bool onFrame(String deviceId, String requestId, Uint8List bytes) {
    if (_orphans.remove(requestId)) return true;
    final stream = _streams[deviceId];
    final request = stream?.inFlight.remove(requestId);
    if (stream == null || request == null) return false;
    _measure(stream, _now - request.sentAt);
    stream
      ..idle = false
      ..seq += 1
      ..lastFrame = bytes;
    for (final viewer in stream.viewers) {
      if (viewer._ready) viewer._deliver(bytes, stream.seq);
    }
    _pump(stream);
    return true;
  }

  /// A TV respondeu que a tela não mudou. Devolve `true` se o pedido era do
  /// controle ao vivo.
  bool onUnchanged(String deviceId, String requestId) {
    if (_orphans.remove(requestId)) return true;
    final stream = _streams[deviceId];
    final request = stream?.inFlight.remove(requestId);
    if (stream == null || request == null) return false;
    stream.idle = true;
    _pump(stream);
    return true;
  }

  /// O pedido [requestId] não vai ter quadro (resposta recusada).
  void onRejected(String deviceId, String requestId) {
    if (_orphans.remove(requestId)) return;
    final stream = _streams[deviceId];
    final request = stream?.inFlight.remove(requestId);
    if (stream == null || request == null) return;
    _failed(stream, request);
  }

  /// A TV avisou que não atendeu o `cmd.screenshot` de id [ref].
  void onError(String deviceId, String ref) {
    final stream = _streams[deviceId];
    if (stream == null) return;
    final entry = stream.inFlight.entries
        .where((e) => e.value.ref == ref)
        .firstOrNull;
    if (entry == null) return;
    stream.inFlight.remove(entry.key);
    _failed(stream, entry.value);
  }

  /// Encerra tudo (ao desligar o servidor).
  void dispose() {
    for (final stream in _streams.values) {
      stream.timer?.cancel();
    }
    _streams.clear();
  }

  void _failed(_Stream stream, _Request request) {
    if (request.keyframe) stream.needKeyframe = true;
    // Erro costuma se repetir (ex.: TV sem site na tela): espera um pouco.
    stream.pausedUntil = _now + retryDelay;
    _pump(stream);
  }

  /// Média móvel do tempo de resposta e ajuste da largura dos quadros.
  void _measure(_Stream stream, Duration elapsed) {
    final ms = elapsed.inMicroseconds / 1000;
    final avg = stream.avgMs = stream.avgMs == null
        ? ms
        : stream.avgMs! * 0.7 + ms * 0.3;
    if (stream.width == liveFrameMaxWidth &&
        avg > slowResponse.inMilliseconds) {
      stream
        ..width = liveFrameMinWidth
        ..avgMs = null;
      _log.info(
        LogEvent('controle ao vivo: TV lenta, quadros menores', {
          'deviceId': stream.deviceId,
          'ms': avg.round(),
        }),
      );
    } else if (stream.width == liveFrameMinWidth &&
        avg < fastResponse.inMilliseconds) {
      stream
        ..width = liveFrameMaxWidth
        ..avgMs = null;
    }
  }

  /// Pede quadros enquanto houver vaga, respeitando o ritmo; senão agenda
  /// a próxima tentativa.
  void _pump(_Stream stream) {
    stream.timer?.cancel();
    stream.timer = null;
    if (!identical(_streams[stream.deviceId], stream)) return;
    final now = _now;

    // Pedidos sem resposta no prazo: a TV perdeu ou caiu.
    stream.inFlight.removeWhere((id, request) {
      final expired = now - request.sentAt >= requestTimeout;
      if (expired) {
        _screenshots.cancelPending(stream.deviceId, id);
        if (request.keyframe) stream.needKeyframe = true;
      }
      return expired;
    });

    final paused = stream.pausedUntil;
    if (paused != null && now < paused) {
      return _schedule(stream, paused - now);
    }
    if (!_hub.isOnline(stream.deviceId)) {
      stream.needKeyframe = true;
      return _schedule(stream, retryDelay);
    }
    // Ninguém pode receber agora: espera um `live.ack`.
    if (!stream.viewers.any((v) => v._ready)) {
      return _scheduleTimeoutCheck(stream);
    }
    while (stream.inFlight.length < liveFramesInFlight) {
      final gap = stream.idle ? liveIdleInterval : liveFrameCooldown;
      final last = stream.lastRequestAt;
      if (last != null && now - last < gap) {
        return _schedule(stream, gap - (now - last));
      }
      if (!_request(stream, now)) return _schedule(stream, retryDelay);
    }
    _scheduleTimeoutCheck(stream);
  }

  void _scheduleTimeoutCheck(_Stream stream) {
    if (stream.inFlight.isEmpty) return;
    final oldest = stream.inFlight.values
        .map((r) => r.sentAt)
        .reduce((a, b) => a < b ? a : b);
    _schedule(stream, oldest + requestTimeout - _now);
  }

  void _schedule(_Stream stream, Duration delay) {
    stream.timer?.cancel();
    stream.timer = Timer(
      delay < Duration.zero ? Duration.zero : delay,
      () => _pump(stream),
    );
  }

  bool _request(_Stream stream, Duration now) {
    final id = stream.deviceId;
    final keyframe = stream.needKeyframe;
    final requestId = _screenshots.begin(id, cooldown: Duration.zero);
    final envelope = Envelope.create(
      MessageTypes.cmdScreenshot,
      payload: ScreenshotRequest(
        requestId: requestId,
        maxWidth: stream.width,
        skipIfUnchanged: !keyframe,
      ).toJson(),
    );
    _screenshots.bindRef(id, requestId, envelope.id);
    if (!_hub.send(id, envelope)) {
      _screenshots.cancel(id, requestId);
      return false;
    }
    stream.inFlight[requestId] = _Request(
      sentAt: now,
      ref: envelope.id,
      keyframe: keyframe,
    );
    stream
      ..lastRequestAt = now
      ..needKeyframe = false;
    return true;
  }
}

class _Stream {
  _Stream(this.deviceId);

  final String deviceId;
  final viewers = <LiveViewer>{};
  final inFlight = <String, _Request>{};
  Timer? timer;
  Duration? lastRequestAt;
  Duration? pausedUntil;

  /// O último quadro veio igual ao anterior: a tela está parada.
  bool idle = false;

  /// O próximo pedido precisa de imagem mesmo sem mudança na tela.
  bool needKeyframe = true;

  int width = liveFrameMaxWidth;
  double? avgMs;
  int seq = 0;
  Uint8List? lastFrame;
}

class _Request {
  const _Request({
    required this.sentAt,
    required this.ref,
    required this.keyframe,
  });

  final Duration sentAt;

  /// Id do envelope `cmd.screenshot`, que a TV cita no `error`.
  final String ref;
  final bool keyframe;
}
