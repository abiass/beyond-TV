import 'dart:async';
import 'dart:typed_data';

import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../support/realtime_support.dart';
import '../support/test_server.dart';

/// JPEG de mentira: só a assinatura e o enchimento.
Uint8List fakeJpeg(int seed, [int length = 64]) => Uint8List.fromList([
  0xFF, 0xD8, 0xFF, 0xE0, //
  ...List.generate(length - 4, (i) => (i + seed) % 251),
]);

/// O que o painel recebe no `/ws/live`: quadros (binário) e avisos (texto).
class LiveInbox {
  LiveInbox(this.channel) {
    channel.stream.listen(
      (data) => _waiter != null ? _take(data) : _queue.add(data),
      onDone: () {
        _done = true;
        _waiter?.completeError(StateError('conexão fechada'));
        _waiter = null;
      },
    );
  }

  final WebSocketChannel channel;
  final _queue = <Object?>[];
  Completer<Object?>? _waiter;
  bool _done = false;

  void _take(Object? data) {
    final waiter = _waiter!;
    _waiter = null;
    waiter.complete(data);
  }

  Future<Object?> next({Duration timeout = const Duration(seconds: 2)}) {
    if (_queue.isNotEmpty) return Future.value(_queue.removeAt(0));
    if (_done) return Future.error(StateError('conexão fechada'));
    final waiter = _waiter = Completer<Object?>();
    return waiter.future.timeout(
      timeout,
      onTimeout: () {
        if (identical(_waiter, waiter)) _waiter = null;
        throw TimeoutException('nada chegou', timeout);
      },
    );
  }

  Future<List<int>> nextFrame() async => await next() as List<int>;

  /// `true` se nada chegar em [wait].
  Future<bool> quiet([Duration wait = const Duration(milliseconds: 400)]) =>
      next(timeout: wait).then((_) => false, onError: (_) => true);

  void ack() =>
      channel.sink.add(Envelope.create(MessageTypes.liveAck).encode());

  Future<int?> closeCode() async {
    try {
      while (true) {
        await next();
      }
    } on StateError {
      return channel.closeCode;
    }
  }
}

void main() {
  late TestServer server;
  late Map<String, String> admin;
  late ({String id, String token}) tv;

  setUp(() async {
    server = await TestServer.start();
    admin = await setupAdmin(server);
    tv = insertDevice(server);
  });

  tearDown(() => server.close());

  Future<(WebSocketChannel, Inbox)> connectTv() async {
    final channel = await connectDevice(server, tv.token);
    final inbox = Inbox(channel);
    sendHello(channel);
    await inbox.nextOfType(MessageTypes.contentSync);
    return (channel, inbox);
  }

  Future<ScreenshotRequest> nextRequest(Inbox inbox) async =>
      ScreenshotRequest.fromJson(
        (await inbox.nextOfType(MessageTypes.cmdScreenshot)).payload,
      );

  void answer(WebSocketChannel tvChannel, String requestId, Uint8List jpeg) =>
      tvChannel.sink.add(
        Envelope.create(
          MessageTypes.screenshotResult,
          payload: ScreenshotResult.fromBytes(
            requestId: requestId,
            mime: 'image/jpeg',
            bytes: jpeg,
          ).toJson(),
        ).encode(),
      );

  void answerUnchanged(WebSocketChannel tvChannel, String requestId) =>
      tvChannel.sink.add(
        Envelope.create(
          MessageTypes.screenshotResult,
          payload: ScreenshotResult.unchanged(requestId: requestId).toJson(),
        ).encode(),
      );

  test('pede quadros sem o painel pedir e entrega em binário', () async {
    final (tvChannel, tvInbox) = await connectTv();
    final live = LiveInbox(await connectLive(server, admin, tv.id));

    // O primeiro pedido exige a imagem; o segundo já vai junto.
    final first = await nextRequest(tvInbox);
    expect(first.skipIfUnchanged, isFalse);
    expect(first.maxWidth, liveFrameMaxWidth);
    final second = await nextRequest(tvInbox);
    expect(second.skipIfUnchanged, isTrue);

    final jpeg = fakeJpeg(1);
    answer(tvChannel, first.requestId, jpeg);
    expect(await live.nextFrame(), jpeg);

    // A resposta abriu vaga: chega outro pedido.
    final third = await nextRequest(tvInbox);
    expect(third.requestId, isNot(second.requestId));
  });

  test('tela parada: "sem mudança" não chega ao painel', () async {
    final (tvChannel, tvInbox) = await connectTv();
    final live = LiveInbox(await connectLive(server, admin, tv.id));

    final first = await nextRequest(tvInbox);
    final second = await nextRequest(tvInbox);
    answer(tvChannel, first.requestId, fakeJpeg(1));
    await live.nextFrame();
    live.ack();
    answerUnchanged(tvChannel, second.requestId);

    expect(await live.quiet(), isTrue);
    // Continua pedindo, mais devagar.
    expect((await nextRequest(tvInbox)).skipIfUnchanged, isTrue);
  });

  test('sem live.ack, o painel recebe no máximo 2 quadros', () async {
    final (tvChannel, tvInbox) = await connectTv();
    final live = LiveInbox(await connectLive(server, admin, tv.id));

    final first = await nextRequest(tvInbox);
    final second = await nextRequest(tvInbox);
    answer(tvChannel, first.requestId, fakeJpeg(1));
    expect(await live.nextFrame(), fakeJpeg(1));
    // Ainda cabe um quadro no painel: o servidor pede o terceiro.
    final third = await nextRequest(tvInbox);
    answer(tvChannel, second.requestId, fakeJpeg(2));
    expect(await live.nextFrame(), fakeJpeg(2));

    // Painel com 2 quadros sem confirmar: o terceiro fica guardado.
    answer(tvChannel, third.requestId, fakeJpeg(3));
    expect(await live.quiet(), isTrue);

    // Confirmou: recebe o quadro mais novo que tinha ficado para trás.
    live.ack();
    expect(await live.nextFrame(), fakeJpeg(3));
  });

  test('live.input vira cmd.input na TV', () async {
    final (_, tvInbox) = await connectTv();
    final channel = await connectLive(server, admin, tv.id);

    channel.sink.add(
      Envelope.create(
        MessageTypes.liveInput,
        payload: const RemoteInput.text('s3nh@').toJson(),
      ).encode(),
    );

    final cmd = await tvInbox.nextOfType(MessageTypes.cmdInput);
    expect(RemoteInput.fromJson(cmd.payload).text, 's3nh@');
  });

  test('entrada com a TV offline avisa o painel', () async {
    final live = LiveInbox(await connectLive(server, admin, tv.id));

    live.channel.sink.add(
      Envelope.create(
        MessageTypes.liveInput,
        payload: const RemoteInput.key('enter').toJson(),
      ).encode(),
    );

    final message = Envelope.decode(await live.next() as String);
    expect(message.type, MessageTypes.deviceInputError);
    expect(message.payload['code'], 'device_offline');
  });

  test('a TV que conecta depois começa a mandar quadros', () async {
    final live = LiveInbox(await connectLive(server, admin, tv.id));
    final (tvChannel, tvInbox) = await connectTv();

    final first = await nextRequest(tvInbox);
    expect(first.skipIfUnchanged, isFalse);
    answer(tvChannel, first.requestId, fakeJpeg(3));
    expect(await live.nextFrame(), fakeJpeg(3));
  });

  test('sem sessão fecha com 4401; TV inexistente, com 4404', () async {
    final anonymous = LiveInbox(await connectLive(server, {}, tv.id));
    expect(await anonymous.closeCode(), WsCloseCodes.unauthorized);

    final missing = LiveInbox(await connectLive(server, admin, 'nao-existe'));
    expect(await missing.closeCode(), WsCloseCodes.notFound);
  });

  test('origem diferente é recusada antes do upgrade', () async {
    expect(
      connectLive(server, admin, tv.id, origin: 'http://evil.example'),
      throwsA(isA<WebSocketChannelException>()),
    );
  });

  test('o painel fecha: o servidor para de pedir quadros', () async {
    final (_, tvInbox) = await connectTv();
    final channel = await connectLive(server, admin, tv.id);
    await nextRequest(tvInbox);
    await nextRequest(tvInbox);

    await channel.sink.close();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(
      tvInbox
          .nextOfType(MessageTypes.cmdScreenshot)
          .timeout(const Duration(milliseconds: 500)),
      throwsA(isA<TimeoutException>()),
    );
  });
}
