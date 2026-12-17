import 'package:beyond_protocol/beyond_protocol.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Abre um WebSocket. Os testes trocam por um falso para não usar a rede.
typedef SocketConnector = Future<WebSocketChannel> Function(
  Uri uri,
  Map<String, String> headers,
);

/// Prazo para abrir a conexão e concluir o upgrade do WebSocket.
///
/// Sem ele, uma conexão aberta enquanto o PC do servidor dormia podia ficar
/// pendurada para sempre: o TCP fica `ESTABLISHED` na TV, o PC já esqueceu
/// a conexão, e a TV espera a resposta do upgrade sem nunca mandar nada.
const defaultConnectTimeout = Duration(seconds: 10);

/// Conector real: espera o upgrade terminar antes de devolver o canal.
Future<WebSocketChannel> ioConnector(
  Uri uri,
  Map<String, String> headers,
) async {
  final channel = IOWebSocketChannel.connect(
    uri,
    headers: headers,
    pingInterval: heartbeatInterval,
    connectTimeout: defaultConnectTimeout,
  );
  await channel.ready;
  return channel;
}
