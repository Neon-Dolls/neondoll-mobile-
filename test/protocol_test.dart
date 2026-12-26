import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neondoll_mobile/protocol.dart';

void main() {
  test('portable transcript uses domain and big-endian length prefixes', () {
    final message = signedMessage('example', [text('one')]);
    expect(utf8.decode(message.sublist(0, 17)), 'NEONDOLL-SIGN-V1\u0000');
    expect(message.sublist(17, 21), [0, 0, 0, 7]);
    expect(utf8.decode(message.sublist(21, 28)), 'example');
    expect(message.sublist(28, 32), [0, 0, 0, 3]);
  });

  test(
    'Ed25519 transcript signatures verify and reject changed fields',
    () async {
      final key = await Ed25519().newKeyPair();
      final publicKey = await key.extractPublicKey();
      final signature = await signTranscript(key, 'body.auth.accept', [
        text('core'),
        text('body'),
      ]);
      expect(
        await verifyTranscript(publicKey, signature, 'body.auth.accept', [
          text('core'),
          text('body'),
        ]),
        isTrue,
      );
      expect(
        await verifyTranscript(publicKey, signature, 'body.auth.accept', [
          text('core'),
          text('other'),
        ]),
        isFalse,
      );
    },
  );

  test('network provisioning requires an explicit UDP endpoint', () {
    expect(
      () => NetworkProvision.fromJson({
        'body_addresses': ['fd00::2/128'],
        'core_addresses': ['fd00::1'],
      }),
      throwsFormatException,
    );
  });

  test('pending enrollment rejects a changed discovery signing key', () {
    final pending = PendingEnrollmentRecovery(
      invitationJson: '{}',
      requestId: 'request-1',
      bodyNonce: 'nonce',
      coreId: 'core-1',
      corePublicKey: 'trusted-key',
      bodySeed: 'seed',
      wgPrivateKey: 'wg-private',
      wgPublicKey: 'wg-public',
    );
    expect(
      () => pending.requireDiscoveredIdentity({
        'core_id': 'core-1',
        'public_key': 'changed-key',
      }),
      throwsStateError,
    );
  });

  test('pending enrollment rejects a mismatched Body fingerprint', () async {
    final pair = await Ed25519().newKeyPair();
    final publicKey = await pair.extractPublicKey();
    final pending = PendingEnrollmentRecovery(
      invitationJson: '{}',
      requestId: 'request-1',
      bodyNonce: 'nonce',
      coreId: 'core-1',
      corePublicKey: 'trusted-key',
      bodySeed: 'seed',
      wgPrivateKey: 'wg-private',
      wgPublicKey: 'wg-public',
    );
    expect(
      pending.requireReceiptBinding({
        'request_id': 'request-1',
        'core_id': 'core-1',
        'body_public_key_fingerprint': '00',
      }, publicKey),
      throwsStateError,
    );
  });

  test('Mobile chat interaction carries the Core-resolved Doll ID', () {
    final frame = mobileChatInteraction(
      sessionId: 'session-1',
      eventId: 'event-1',
      dollId: 'doll-actual',
      textValue: 'Where am I?',
      timestamp: DateTime.utc(2026, 12, 26, 12),
    );
    final event = map(frame['event']);
    expect(frame['type'], 'interaction');
    expect(event['doll_id'], 'doll-actual');
    expect(map(event['payload'])['text'], 'Where am I?');
  });
}
