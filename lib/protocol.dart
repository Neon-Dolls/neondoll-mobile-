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
