import 'dart:convert';
import 'dart:typed_data';

import 'json_fields.dart';

/// Tamanho máximo de uma captura de tela, depois de decodificada.
const maxScreenshotBytes = 2 * 1024 * 1024;

/// Largura máxima da captura; a TV reduz mantendo a proporção.
const screenshotMaxWidth = 1280;

/// Intervalo mínimo entre capturas da mesma TV.
const screenshotCooldown = Duration(seconds: 5);

/// MIME aceitos numa captura.
const screenshotMimes = {'image/jpeg', 'image/png'};

/// Largura dos quadros do controle ao vivo: menor, para chegarem rápido.
const liveFrameMaxWidth = 960;

/// Largura dos quadros quando a TV demora para capturar: menos pixels para
/// copiar, comprimir e enviar.
const liveFrameMinWidth = 720;

/// Intervalo mínimo entre quadros do controle ao vivo da mesma TV.
const liveFrameCooldown = Duration(milliseconds: 100);

/// Intervalo entre quadros enquanto a tela da TV não muda.
const liveIdleInterval = Duration(milliseconds: 300);

/// Quadros pedidos à TV ao mesmo tempo: enquanto um viaja, ela já captura
/// o seguinte.
const liveFramesInFlight = 2;

/// Payload do `cmd.screenshot`: o servidor pede uma captura.
final class ScreenshotRequest {
  const ScreenshotRequest({
    required this.requestId,
    this.maxWidth,
    this.skipIfUnchanged = false,
  });

  factory ScreenshotRequest.fromJson(Map<String, Object?> json) =>
      ScreenshotRequest(
        requestId: json.field<String>('requestId'),
        maxWidth: json.optionalField<int>('maxWidth'),
        skipIfUnchanged: json.optionalField<bool>('skipIfUnchanged') ?? false,
      );

  final String requestId;

  /// Largura máxima pedida; sem ela, [screenshotMaxWidth].
  final int? maxWidth;

  /// Controle ao vivo (1.4): se a tela não mudou desde a última captura
  /// enviada, a TV responde [ScreenshotResult.unchanged] em vez da imagem.
  /// TVs antigas ignoram o campo e mandam a imagem sempre.
  final bool skipIfUnchanged;

  Map<String, Object?> toJson() => {
        'requestId': requestId,
        if (maxWidth != null) 'maxWidth': maxWidth,
        if (skipIfUnchanged) 'skipIfUnchanged': true,
      };
}

/// Payload do `screenshot.result`: a imagem em base64, ou só o aviso de que
/// a tela não mudou ([unchanged]).
final class ScreenshotResult {
  const ScreenshotResult({
    required this.requestId,
    required this.mime,
    required this.data,
  }) : unchanged = false;

  /// A tela está igual à da última captura enviada: não há imagem.
  const ScreenshotResult.unchanged({required this.requestId})
      : mime = '',
        data = '',
        unchanged = true;

  factory ScreenshotResult.fromBytes({
    required String requestId,
    required String mime,
    required Uint8List bytes,
  }) =>
      ScreenshotResult(
        requestId: requestId,
        mime: mime,
        data: base64Encode(bytes),
      );

  factory ScreenshotResult.fromJson(Map<String, Object?> json) {
    final requestId = json.field<String>('requestId');
    if (json.optionalField<bool>('unchanged') ?? false) {
      return ScreenshotResult.unchanged(requestId: requestId);
    }
    return ScreenshotResult(
      requestId: requestId,
      mime: json.field<String>('mime'),
      data: json.field<String>('data'),
    );
  }

  final String requestId;

  /// Um de [screenshotMimes]; vazio quando [unchanged].
  final String mime;

  /// Imagem em base64 (padrão, com `=`); vazio quando [unchanged].
  final String data;

  /// A TV não mandou imagem porque a tela não mudou (só em resposta a um
  /// pedido com [ScreenshotRequest.skipIfUnchanged]).
  final bool unchanged;

  /// Os bytes da imagem. Lança [FormatException] se [data] não é base64.
  Uint8List get bytes => base64Decode(data);

  Map<String, Object?> toJson() => unchanged
      ? {'requestId': requestId, 'unchanged': true}
      : {'requestId': requestId, 'mime': mime, 'data': data};

  @override
  String toString() =>
      'ScreenshotResult($requestId, ${unchanged ? 'unchanged' : mime})';
}

/// Payload do `error`: a TV não conseguiu atender a mensagem [ref].
final class ErrorPayload {
  const ErrorPayload({
    required this.ref,
    required this.code,
    required this.message,
  });

  factory ErrorPayload.fromJson(Map<String, Object?> json) => ErrorPayload(
        ref: json.field<String>('ref'),
        code: json.field<String>('code'),
        message: json.field<String>('message'),
      );

  /// `id` do envelope que falhou.
  final String ref;
  final String code;
  final String message;

  Map<String, Object?> toJson() => {
        'ref': ref,
        'code': code,
        'message': message,
      };
}

/// Payload do evento `device.screenshot` para o painel: há captura nova.
final class DeviceScreenshotEvent {
  DeviceScreenshotEvent({required this.deviceId, required DateTime capturedAt})
      : capturedAt = capturedAt.toUtc();

  factory DeviceScreenshotEvent.fromJson(Map<String, Object?> json) =>
      DeviceScreenshotEvent(
        deviceId: json.field<String>('deviceId'),
        capturedAt: json.dateField('capturedAt'),
      );

  final String deviceId;
  final DateTime capturedAt;

  Map<String, Object?> toJson() => {
        'deviceId': deviceId,
        'capturedAt': capturedAt.toIso8601String(),
      };
}

/// Uma linha do log de auditoria (`GET /api/v1/audit`).
final class AuditEntry {
  AuditEntry({
    required this.id,
    required DateTime at,
    required this.method,
    required this.path,
    required this.status,
    this.adminId,
    this.adminName,
    this.ip,
  }) : at = at.toUtc();

  factory AuditEntry.fromJson(Map<String, Object?> json) => AuditEntry(
        id: json.field<int>('id'),
        at: json.dateField('at'),
        method: json.field<String>('method'),
        path: json.field<String>('path'),
        status: json.field<int>('status'),
        adminId: json.optionalField<int>('adminId'),
        adminName: json.optionalField<String>('adminName'),
        ip: json.optionalField<String>('ip'),
      );

  final int id;
  final DateTime at;

  /// Método HTTP (`POST`, `PUT`, `PATCH` ou `DELETE`).
  final String method;

  /// Caminho sem query string, ex.: `/api/v1/devices/abc/content`.
  final String path;

  /// Status HTTP da resposta.
  final int status;

  /// Admin da sessão; `null` em login, setup ou sessão inválida.
  final int? adminId;
  final String? adminName;

  /// IP de origem da requisição.
  final String? ip;

  Map<String, Object?> toJson() => {
        'id': id,
        'at': at.toIso8601String(),
        'method': method,
        'path': path,
        'status': status,
        'adminId': adminId,
        'adminName': adminName,
        'ip': ip,
      };
}
