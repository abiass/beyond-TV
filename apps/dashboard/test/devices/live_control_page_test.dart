import 'dart:ui' as ui;

import 'package:beyond_dashboard/src/api/api_client.dart';
import 'package:beyond_dashboard/src/auth/auth_controller.dart';
import 'package:beyond_dashboard/src/devices/live_control_page.dart';
import 'package:beyond_dashboard/src/realtime/admin_events.dart';
import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_admin_socket.dart';
import '../support/fake_api.dart';

/// Canal cujo `ready` falha, como um servidor fora do ar.
class _FailingSocket extends FakeAdminSocket {
  @override
  Future<void> get ready => Future<void>.error(StateError('sem conexão'));
}

void main() {
  late FakeApi api;
  late FakeAdminSocket events;
  late FakeAdminSocket live;
  late List<Uri> liveUris;
  late List<Uint8List> decoded;
  ui.Image? testImage;

  setUp(() {
    api = FakeApi(adminPassword: 'x', loggedIn: true)
      ..devices.add(
        DeviceSummary(
          id: 'a',
          name: 'Recepção',
          online: true,
          createdAt: DateTime.utc(2026, 10, 1),
        ),
      );
    events = FakeAdminSocket();
    live = FakeAdminSocket();
    liveUris = [];
    decoded = [];
  });

  Future<void> open(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1600, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    testImage ??= await tester.runAsync(
      () => createTestImage(width: 16, height: 9),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          adminSocketConnectorProvider.overrideWithValue((uri) {
            if (!uri.path.startsWith(WsPaths.live)) return events;
            liveUris.add(uri);
            return live;
          }),
          liveFrameDecoderProvider.overrideWithValue((bytes) async {
            decoded.add(bytes);
            return testImage!.clone();
          }),
        ],
        child: const MaterialApp(home: LiveControlPage(id: 'a')),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// O servidor manda um quadro (JPEG em binário).
  Future<void> frame(WidgetTester tester, int seed) async {
    live.emitRaw(Uint8List.fromList([0xFF, 0xD8, seed]));
    await tester.pump();
    await tester.pump();
  }

  List<RemoteInput> sentInputs() => [
        for (final e in live.sentOfType(MessageTypes.liveInput))
          RemoteInput.fromJson(e.payload),
      ];

  /// Área da imagem da TV (o quadro 16:9).
  Finder screen() => find.byType(AspectRatio);

  /// Deixa a fila de envios andar.
  Future<void> flush(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
  }

  testWidgets('abre o canal ao vivo e mostra os quadros', (tester) async {
    await open(tester);

    expect(api.liveStarted, ['a']);
    expect(liveUris.single.toString(), 'ws://localhost:8080/ws/live/a');
    expect(find.text('Controlar Recepção'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await frame(tester, 1);

    expect(find.byKey(const ValueKey('tela-da-tv')), findsOneWidget);
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.text('Conectando à TV…'), findsNothing);
  });

  testWidgets('confirma cada quadro depois de desenhar', (tester) async {
    await open(tester);

    await frame(tester, 1);
    await frame(tester, 2);

    expect(decoded.map((b) => b.last), [1, 2]);
    expect(live.sentOfType(MessageTypes.liveAck), hasLength(2));
  });

  testWidgets('clique vira toque na mesma posição da TV', (tester) async {
    await open(tester);
    final box = tester.getRect(screen());

    await tester.tapAt(box.topLeft + Offset(box.width / 4, box.height * 3 / 4));
    await flush(tester);

    final tap = sentInputs().single;
    expect(tap.kind, RemoteInputKind.tap);
    expect(tap.x, closeTo(0.25, 0.01));
    expect(tap.y, closeTo(0.75, 0.01));
    // Com o canal aberto, nada vai pela API.
    expect(api.inputs, isEmpty);
  });

  testWidgets('digitação vai em lote e as teclas em ordem', (tester) async {
    await open(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA, character: 'a');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB, character: 'b');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await flush(tester);

    expect([
      for (final i in sentInputs()) i.toJson(),
    ], [
      {'kind': 'text', 'text': 'ab'},
      {'kind': 'key', 'key': 'enter'},
    ]);
  });

  testWidgets('Shift+Tab volta um campo', (tester) async {
    await open(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await flush(tester);

    expect(sentInputs().single.key, RemoteKeys.shiftTab);
  });

  testWidgets('roda do mouse rola a página da TV', (tester) async {
    await open(tester);
    final center = tester.getCenter(screen());
    final pointer = TestPointer(1, PointerDeviceKind.mouse);

    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 300)));
    await flush(tester);

    final scroll = sentInputs().single;
    expect(scroll.kind, RemoteInputKind.scroll);
    expect(scroll.dy, greaterThan(0));
  });

  testWidgets('sem o canal ao vivo, a entrada vai pela API', (tester) async {
    live = _FailingSocket();
    await open(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await flush(tester);

    expect(api.inputs.single.key, RemoteKeys.enter);
  });

  testWidgets('mostra o motivo quando a TV não executa', (tester) async {
    await open(tester);

    live.emit(
      Envelope.create(
        MessageTypes.deviceInputError,
        payload: {
          'deviceId': 'a',
          'code': 'input_failed',
          'message': 'Nenhum campo de texto selecionado.',
        },
      ),
    );
    await tester.pump();

    expect(find.text('Nenhum campo de texto selecionado.'), findsOneWidget);
  });

  testWidgets('TV offline: avisa e registra a abertura depois', (tester) async {
    api.liveError = const ApiException(
      'A TV está offline.',
      code: 'device_offline',
      status: 409,
    );
    await open(tester);

    expect(find.text('A TV está offline.'), findsOneWidget);

    api.liveError = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(api.liveStarted, ['a']);
  });

  testWidgets('TV removida: para de tentar', (tester) async {
    await open(tester);

    live.closeWith(WsCloseCodes.notFound);
    await tester.pump();

    expect(find.text('Esta TV não existe mais.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(liveUris, hasLength(1));
  });
}
