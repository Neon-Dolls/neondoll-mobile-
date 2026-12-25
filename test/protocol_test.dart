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
}
