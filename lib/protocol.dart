import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const signingDomain = 'NEONDOLL-SIGN-V1\u0000';

String rawUrl(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');
Uint8List rawUrlDecode(String value) =>
    Uint8List.fromList(base64Url.decode(base64Url.normalize(value)));

Uint8List signedMessage(String type, List<List<int>> fields) {
  final builder = BytesBuilder()..add(utf8.encode(signingDomain));
  void field(List<int> value) {
    if (value.isEmpty || value.length > 256)
      throw const FormatException('signed field length must be 1..256 bytes');
    builder.add(Uint8List(4)..buffer.asByteData().setUint32(0, value.length));
    builder.add(value);
  }

  field(utf8.encode(type));
  for (final value in fields) {
    field(value);
  }
  return builder.takeBytes();
}

Future<String> signTranscript(
  SimpleKeyPair key,
  String type,
  List<List<int>> fields,
) async {
  final signature = await Ed25519().sign(
    signedMessage(type, fields),
    keyPair: key,
  );
  return rawUrl(signature.bytes);
}

Future<bool> verifyTranscript(
  SimplePublicKey key,
  String signature,
  String type,
  List<List<int>> fields,
) => Ed25519().verify(
  signedMessage(type, fields),
  signature: Signature(rawUrlDecode(signature), publicKey: key),
);

List<int> text(String value) => utf8.encode(value);

Map<String, dynamic> map(Object? value) =>
    Map<String, dynamic>.from(value! as Map);

Map<String, dynamic> mobileChatInteraction({
  required String sessionId,
  required String eventId,
  required String dollId,
  required String textValue,
  required DateTime timestamp,
}) => {
  'version': 1,
  'type': 'interaction',
  'session_id': sessionId,
  'event': {
    'id': eventId,
    'type': 'message',
    'timestamp': timestamp.toUtc().toIso8601String(),
    'source': 'body',
    'doll_id': dollId,
    'payload': {'text': textValue},
  },
};

Future<String> bodyKeyFingerprint(SimplePublicKey key) async {
  final digest = await Sha256().hash(key.bytes);
  return digest.bytes
      .map((value) => value.toRadixString(16).padLeft(2, '0'))
      .join();
}

class PendingEnrollmentRecovery {
  const PendingEnrollmentRecovery({
    required this.invitationJson,
    required this.requestId,
    required this.bodyNonce,
    required this.coreId,
    required this.corePublicKey,
    required this.bodySeed,
    required this.wgPrivateKey,
    required this.wgPublicKey,
  });

  final String invitationJson;
  final String requestId;
  final String bodyNonce;
  final String coreId;
  final String corePublicKey;
  final String bodySeed;
  final String wgPrivateKey;
  final String wgPublicKey;

  factory PendingEnrollmentRecovery.fromJson(Map<String, dynamic> value) =>
      PendingEnrollmentRecovery(
        invitationJson: value['invitation_json'] as String,
        requestId: value['request_id'] as String,
        bodyNonce: value['body_nonce'] as String,
        coreId: value['core_id'] as String,
        corePublicKey: value['core_public_key'] as String,
        bodySeed: value['body_seed'] as String,
        wgPrivateKey: value['wg_private_key'] as String,
        wgPublicKey: value['wg_public_key'] as String,
      );

  Map<String, dynamic> toJson() => {
    'invitation_json': invitationJson,
    'request_id': requestId,
    'body_nonce': bodyNonce,
    'core_id': coreId,
    'core_public_key': corePublicKey,
    'body_seed': bodySeed,
    'wg_private_key': wgPrivateKey,
    'wg_public_key': wgPublicKey,
  };

  void requireDiscoveredIdentity(Map<String, dynamic> identity) {
    if (identity['core_id'] != coreId ||
        identity['public_key'] != corePublicKey) {
      throw StateError(
        'Core discovery identity changed during enrollment recovery',
      );
    }
  }

  Future<void> requireReceiptBinding(
    Map<String, dynamic> receipt,
    SimplePublicKey bodyPublicKey,
  ) async {
    if (receipt['request_id'] != requestId || receipt['core_id'] != coreId) {
      throw StateError(
        'Enrollment receipt is not bound to the pending request',
      );
    }
    if (receipt['body_public_key_fingerprint'] !=
        await bodyKeyFingerprint(bodyPublicKey)) {
      throw StateError('Enrollment receipt Body key fingerprint mismatch');
    }
  }
}

class NetworkProvision {
  NetworkProvision({
    required this.bodyAddress,
    required this.coreAddress,
    required this.coreWgPublicKey,
    required this.coreUdpEndpoint,
    required this.dollLinkPort,
    required this.allowedIps,
    required this.signature,
  });

  final String bodyAddress;
  final String coreAddress;
  final String coreWgPublicKey;
  final String coreUdpEndpoint;
  final int dollLinkPort;
  final List<String> allowedIps;
  final String signature;

  factory NetworkProvision.fromJson(Map<String, dynamic> json) {
    final body = List<String>.from(json['body_addresses'] as List? ?? const []);
    final core = List<String>.from(json['core_addresses'] as List? ?? const []);
    final endpoint = json['core_udp_endpoint'] as String? ?? '';
    if (body.isEmpty ||
        core.isEmpty ||
        endpoint.isEmpty ||
        !endpoint.contains(':')) {
      throw const FormatException(
        'enrollment did not provision Android WireGuard addresses and direct UDP endpoint',
      );
    }
    return NetworkProvision(
      bodyAddress: body.first,
      coreAddress: core.first.split('/').first,
      coreWgPublicKey: json['core_wg_public_key'] as String? ?? '',
      coreUdpEndpoint: endpoint,
      dollLinkPort: json['doll_link_port'] as int? ?? 0,
      allowedIps: List<String>.from(json['allowed_ips'] as List? ?? core),
      signature: json['signature'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'body_addresses': [bodyAddress],
    'core_addresses': [coreAddress],
    'core_wg_public_key': coreWgPublicKey,
    'core_udp_endpoint': coreUdpEndpoint,
    'doll_link_port': dollLinkPort,
    'allowed_ips': allowedIps,
    'signature': signature,
  };
}
