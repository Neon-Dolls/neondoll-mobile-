import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'protocol.dart';

enum LinkState { unpaired, paired, tunnelUp, coreAuthenticated }

class ChatLine {
  ChatLine(this.text, this.mine);
  final String text;
  final bool mine;
}

class SavedPlace {
  SavedPlace({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    this.radiusMeters = 100,
  });
  final String id, name;
  final double latitude, longitude, radiusMeters;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'latitude': latitude,
    'longitude': longitude,
    'radius_meters': radiusMeters,
  };
  factory SavedPlace.fromJson(Map<String, dynamic> j) => SavedPlace(
    id: j['id'] as String,
    name: j['name'] as String,
    latitude: (j['latitude'] as num).toDouble(),
    longitude: (j['longitude'] as num).toDouble(),
    radiusMeters: (j['radius_meters'] as num).toDouble(),
  );
}

class BodyController extends ChangeNotifier {
  static const platform = MethodChannel('dolls.neon/body_platform');
  static const locationEvents = EventChannel('dolls.neon/location_events');
  static const tunnelEvents = EventChannel('dolls.neon/tunnel_events');
  static const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  final _uuid = const Uuid();
  LinkState state = LinkState.unpaired;
  String statusDetail = 'Not paired';
  String dollName = 'Neon Doll';
  final messages = <ChatLine>[];
  bool busy = false;
  SavedPlace? savedPlace;
  bool reportingActive = false;
  bool? _wasInside;
  WebSocketChannel? _socket;
  StreamSubscription? _socketSub, _locationSub, _tunnelSub;
  Timer? _geoRetry;
  Timer? _reconnectTimer;
  bool _dialing = false;
  bool _tunnelIsUp = false;
  bool _explicitDisconnect = false;
  int _reconnectAttempt = 0;
  final Map<String, Map<String, dynamic>> _pendingGeo = {};
  NetworkProvision? _network;
  Map<String, dynamic>? _receipt;
  String? _coreId,
      _corePublicKey,
      _bodySeed,
      _wgPrivate,
      _wgPublic,
      _sessionId,
      _dollId;

  Future<void> restore() async {
    _tunnelSub ??= tunnelEvents.receiveBroadcastStream().listen(_onTunnelState);
    final pendingRaw = await storage.read(key: 'enrollment.pending');
    final pending = pendingRaw == null
        ? null
        : PendingEnrollmentRecovery.fromJson(map(jsonDecode(pendingRaw)));
    if (pending != null) {
      _coreId = pending.coreId;
      _corePublicKey = pending.corePublicKey;
      _bodySeed = pending.bodySeed;
      _wgPrivate = pending.wgPrivateKey;
      _wgPublic = pending.wgPublicKey;
    }
    _bodySeed ??= await storage.read(key: 'body.ed25519.seed');
    _wgPrivate ??= await storage.read(key: 'body.wg.private');
    _wgPublic ??= await storage.read(key: 'body.wg.public');
    _coreId ??= await storage.read(key: 'core.id');
    _corePublicKey ??= await storage.read(key: 'core.ed25519.public');
    final receipt = await storage.read(key: 'enrollment.receipt');
    final network = await storage.read(key: 'enrollment.network');
    final place = await storage.read(key: 'location.place');
    final pendingGeo = await storage.read(key: 'location.pending');
    if (pendingGeo != null) {
      for (final item in jsonDecode(pendingGeo) as List) {
        final frame = map(item);
        _pendingGeo[frame['id'] as String] = frame;
      }
    }
    if (place != null) savedPlace = SavedPlace.fromJson(map(jsonDecode(place)));
    if (receipt != null && network != null) {
      _receipt = map(jsonDecode(receipt));
      _network = NetworkProvision.fromJson(map(jsonDecode(network)));
      state = LinkState.paired;
      statusDetail = 'Paired';
      notifyListeners();
      await connect();
    } else {
      if (pending != null) await enroll(pending.invitationJson);
    }
  }

  Future<SimpleKeyPair> _bodyKey() async {
    if (_bodySeed == null) {
      final pair = await Ed25519().newKeyPair();
      _bodySeed = rawUrl(await pair.extractPrivateKeyBytes());
      await storage.write(key: 'body.ed25519.seed', value: _bodySeed);
      return pair;
    }
    return Ed25519().newKeyPairFromSeed(rawUrlDecode(_bodySeed!));
  }

  Future<void> enroll(String invitationJson) async {
    busy = true;
    statusDetail = 'Enrolling';
    notifyListeners();
    try {
      if (_receipt != null)
        throw StateError(
          'Already enrolled; reset is deliberately not implicit',
        );
      final invitation = map(jsonDecode(invitationJson));
      final endpoints = invitation['bootstrap_endpoints'] as List? ?? const [];
      final bootstrap = endpoints
          .map((e) => map(e)['url'] as String)
          .firstWhere((e) => e.startsWith('https://'), orElse: () => '');
      if (bootstrap.isEmpty)
        throw const FormatException(
          'A direct HTTPS bootstrap endpoint is required',
        );
      final identityResponse = await http.get(
        Uri.parse('$bootstrap/v1/core/identity'),
      );
      if (identityResponse.statusCode != 200)
        throw StateError(
          'Core identity request failed (${identityResponse.statusCode})',
        );
      final identity = map(jsonDecode(identityResponse.body));
      final advertisedCoreId = invitation['core_id'] as String?;
      if (advertisedCoreId != null && advertisedCoreId != identity['core_id'])
        throw StateError('Invitation Core identity mismatch');
      final pendingRaw = await storage.read(key: 'enrollment.pending');
      var pending = pendingRaw == null
          ? null
          : PendingEnrollmentRecovery.fromJson(map(jsonDecode(pendingRaw)));
      if (pending != null) {
        pending.requireDiscoveredIdentity(identity);
        if (pending.invitationJson != invitationJson) {
          throw StateError(
            'A different invitation cannot replace pending enrollment',
          );
        }
        _coreId = pending.coreId;
        _corePublicKey = pending.corePublicKey;
        _bodySeed = pending.bodySeed;
        _wgPrivate = pending.wgPrivateKey;
        _wgPublic = pending.wgPublicKey;
      } else {
        _coreId = identity['core_id'] as String;
        _corePublicKey = identity['public_key'] as String;
      }
      final bodyKey = await _bodyKey();
      final bodyPublic = await bodyKey.extractPublicKey();
      if (_wgPrivate == null || _wgPublic == null) {
        final keys = Map<String, dynamic>.from(
          await platform.invokeMethod('generateWireGuardKey') as Map,
        );
        _wgPrivate = keys['privateKey'] as String;
        _wgPublic = keys['publicKey'] as String;
      }
      final requestId = pending?.requestId ?? _uuid.v4();
      final nonce = pending == null
          ? List<int>.generate(32, (_) => Random.secure().nextInt(256))
          : rawUrlDecode(pending.bodyNonce);
      final invitationId = invitation['invitation_id'] as String;
      final secret = invitation['invitation_secret'] as String;
      pending ??= PendingEnrollmentRecovery(
        invitationJson: invitationJson,
        requestId: requestId,
        bodyNonce: rawUrl(nonce),
        coreId: _coreId!,
        corePublicKey: _corePublicKey!,
        bodySeed: _bodySeed!,
        wgPrivateKey: _wgPrivate!,
        wgPublicKey: _wgPublic!,
      );
      // One encrypted record is the recovery authority. It is durable before
      // redemption so a committed-but-lost response replays identical proof.
      await storage.write(
        key: 'enrollment.pending',
        value: jsonEncode(pending.toJson()),
      );
      final fields = [
        text(_coreId!),
        text(requestId),
        text(invitationId),
        text(secret),
        bodyPublic.bytes,
        base64Decode(_wgPublic!),
        nonce,
      ];
      final request = <String, dynamic>{
        'version': 1,
        'request_id': requestId,
        'core_id': _coreId,
        'invitation_id': invitationId,
        'invitation_secret': secret,
        'body_public_key': rawUrl(bodyPublic.bytes),
        'wg_public_key': _wgPublic,
        'body_nonce': rawUrl(nonce),
        'metadata': {
          'implementation': 'neondoll-mobile',
          'platform': 'android',
        },
      };
      request['signature'] = await signTranscript(
        bodyKey,
        'enrollment.redeem',
        fields,
      );
      final response = await http.post(
        Uri.parse('$bootstrap/v1/body/enrollment/redeem'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode(request),
      );
      if (response.statusCode != 200)
        throw StateError('Enrollment rejected (${response.statusCode})');
      final envelope = map(jsonDecode(response.body));
      final receipt = envelope['receipt'] == null
          ? envelope
          : map(envelope['receipt']);
      final networkJson = map(envelope['network'] ?? receipt['network']);
      final network = NetworkProvision.fromJson(networkJson);
      final coreKey = SimplePublicKey(
        rawUrlDecode(_corePublicKey!),
        type: KeyPairType.ed25519,
      );
      final ok = await verifyTranscript(
        coreKey,
        receipt['signature'] as String,
        'enrollment.receipt',
        [
          text(receipt['core_id'] as String),
          text(receipt['request_id'] as String),
          text(receipt['body_id'] as String),
          text(receipt['body_public_key_fingerprint'] as String),
          text(receipt['membership_reference'] as String),
          text(receipt['issued_at'] as String),
        ],
      );
      if (!ok ||
          receipt['core_id'] != _coreId ||
          receipt['request_id'] != requestId)
        throw StateError('Invalid Core enrollment receipt');
      await pending.requireReceiptBinding(receipt, bodyPublic);
      final networkOk = await verifyTranscript(
        coreKey,
        network.signature,
        'enrollment.network',
        [
          text(receipt['core_id'] as String),
          text(receipt['body_id'] as String),
          text(receipt['membership_reference'] as String),
          text(network.bodyAddress),
          text(network.coreAddress),
          base64Decode(network.coreWgPublicKey),
          text(network.coreUdpEndpoint),
          text(network.dollLinkPort.toString()),
          text(network.allowedIps.join(',')),
        ],
      );
      if (!networkOk) throw StateError('Invalid signed WireGuard provisioning');
      await storage.write(key: 'core.id', value: _coreId);
      await storage.write(key: 'core.ed25519.public', value: _corePublicKey);
      await storage.write(key: 'body.wg.private', value: _wgPrivate);
      await storage.write(key: 'body.wg.public', value: _wgPublic);
      await storage.write(
        key: 'enrollment.receipt',
        value: jsonEncode(receipt),
      );
      await storage.write(
        key: 'enrollment.network',
        value: jsonEncode(network.toJson()),
      );
      _receipt = receipt;
      _network = network;
      await storage.delete(key: 'enrollment.pending');
      state = LinkState.paired;
      statusDetail = 'Paired';
      await connect();
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> connect() async {
    final n = _network;
    if (n == null || _wgPrivate == null) return;
    _explicitDisconnect = false;
    _tunnelIsUp = false;
    await _cancelReconnectAndCloseSocket();
    await platform.invokeMethod('tunnelDown').catchError((_) => null);
    final config =
        '[Interface]\nPrivateKey = $_wgPrivate\nAddress = ${n.bodyAddress}\n\n[Peer]\nPublicKey = ${n.coreWgPublicKey}\nEndpoint = ${n.coreUdpEndpoint}\nAllowedIPs = ${n.allowedIps.join(', ')}\nPersistentKeepalive = 25\n';
    await platform.invokeMethod('tunnelUp', {'config': config});
    _tunnelIsUp = true;
    state = LinkState.tunnelUp;
    statusDetail = 'Tunnel up';
    notifyListeners();
    await _openDollLink();
  }

  Future<void> _openDollLink() async {
    final n = _network!;
    if (_socket != null || _dialing || !_tunnelIsUp || _explicitDisconnect) {
      return;
    }
    _dialing = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (n.dollLinkPort <= 0)
      throw StateError('Missing provisioned Doll Link overlay port');
    final host = n.coreAddress.contains(':')
        ? '[${n.coreAddress}]'
        : n.coreAddress;
    try {
      final socket = WebSocketChannel.connect(
        Uri.parse('ws://$host:${n.dollLinkPort}/ws'),
      );
      _socket = socket;
      _socketSub = socket.stream.listen(
        _onFrame,
        onError: (_) => unawaited(_linkLost(socket)),
        onDone: () => unawaited(_linkLost(socket)),
      );
      await socket.ready;
      if (_socket != socket || !_tunnelIsUp || _explicitDisconnect) return;
      _reconnectAttempt = 0;
      final nonce = rawUrl(
        List<int>.generate(32, (_) => Random.secure().nextInt(256)),
      );
      socket.sink.add(
        jsonEncode({
          'version': 1,
          'type': 'body.auth.hello',
          'body_id': _receipt!['body_id'],
          'body_nonce': nonce,
          'algorithms': ['Ed25519'],
        }),
      );
    } catch (_) {
      await _linkLost(_socket);
    } finally {
      _dialing = false;
    }
  }

  Future<void> _onFrame(dynamic raw) async {
    final frame = map(jsonDecode(raw as String));
    switch (frame['type']) {
      case 'body.auth.challenge':
        final coreKey = SimplePublicKey(
          rawUrlDecode(_corePublicKey!),
          type: KeyPairType.ed25519,
        );
        final fields = [
          text(frame['core_id']),
          text(frame['body_id']),
          text(frame['session_id']),
          rawUrlDecode(frame['body_nonce']),
          rawUrlDecode(frame['core_nonce']),
          text(frame['expires_at']),
          text(frame['algorithm']),
        ];
        if (!await verifyTranscript(
          coreKey,
          frame['signature'],
          'body.auth.challenge',
          fields,
        )) {
          await disconnect();
          return;
        }
        final proof = Map<String, dynamic>.from(frame)
          ..['type'] = 'body.auth.proof'
          ..remove('expires_at')
          ..remove('signature');
        proof['signature'] = await signTranscript(
          await _bodyKey(),
          'body.auth.proof',
          [
            text(proof['core_id']),
            text(proof['body_id']),
            text(proof['session_id']),
            rawUrlDecode(proof['body_nonce']),
            rawUrlDecode(proof['core_nonce']),
            text(proof['algorithm']),
          ],
        );
        _socket!.sink.add(jsonEncode(proof));
      case 'body.auth.accept':
        final coreKey = SimplePublicKey(
          rawUrlDecode(_corePublicKey!),
          type: KeyPairType.ed25519,
        );
        if (!await verifyTranscript(
          coreKey,
          frame['signature'],
          'body.auth.accept',
          [
            text(frame['core_id']),
            text(frame['body_id']),
            text(frame['session_id']),
            text(frame['status']),
          ],
        )) {
          await disconnect();
          return;
        }
        state = LinkState.coreAuthenticated;
        statusDetail = 'Core authenticated';
        _sessionId = null;
        notifyListeners();
        _send({
          'type': 'body.capabilities',
          'id': _uuid.v4(),
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'body_id': _receipt!['body_id'],
          'payload': {
            'capabilities': [
              {
                'id': 'location.current',
                'operations': ['read'],
                'available': true,
              },
              {
                'id': 'location.place',
                'operations': ['set_reporting'],
                'available': savedPlace != null,
              },
            ],
          },
        });
        _send({
          'version': 1,
          'type': 'session.list',
          'id': _uuid.v4(),
          'payload': {},
        });
        _flushGeo();
      case 'session.result':
        final sessionPayload = map(frame['payload']);
        if (sessionPayload['status'] != 'ok') return;
        final resolvedDollId = sessionPayload['doll_id'] as String?;
        if (resolvedDollId != null && resolvedDollId.isNotEmpty) {
          _dollId = resolvedDollId;
        }
        if (sessionPayload['operation'] == 'session.list') {
          final sessions = (sessionPayload['sessions'] as List? ?? const [])
              .map((value) => map(value))
              .where(
                (value) =>
                    value['external_conversation_ref'] ==
                    'neondoll-mobile/default',
              )
              .toList();
          if (sessions.isEmpty) {
            _send({
              'version': 1,
              'type': 'session.create',
              'id': _uuid.v4(),
              'payload': {
                'external_conversation_ref': 'neondoll-mobile/default',
              },
            });
          } else {
            _send({
              'version': 1,
              'type': 'session.select',
              'id': _uuid.v4(),
              'payload': {'session_id': sessions.first['session_id']},
            });
          }
        } else {
          _sessionId =
              sessionPayload['session']?['session_id'] as String? ?? _sessionId;
          notifyListeners();
        }
      case 'message':
        final payload = map(frame['payload']);
        messages.add(ChatLine(payload['text'] as String? ?? '', false));
        notifyListeners();
      case 'execution.request':
        unawaited(_handleExecution(frame));
      case 'body.sensor.ack':
        final observationID = frame['observation_id'] as String?;
        final ackStatus = frame['status'] as String?;
        if (observationID != null &&
            _pendingGeo.containsKey(observationID) &&
            (ackStatus == 'accepted' || ackStatus == 'duplicate')) {
          _pendingGeo.remove(observationID);
          await _savePendingGeo();
        }
    }
  }

  Future<void> _handleExecution(Map<String, dynamic> request) async {
    final payload = map(request['payload']);
    Map<String, dynamic> result;
    String status = 'success';
    try {
      if (payload['capability'] == 'location.current' &&
          payload['operation'] == 'read') {
        result = Map<String, dynamic>.from(
          await platform.invokeMethod('currentLocation') as Map,
        );
      } else if (payload['capability'] == 'location.place' &&
          payload['operation'] == 'set_reporting') {
        reportingActive = map(payload['arguments'])['active'] == true;
        if (reportingActive)
          await _startPlaceReporting();
        else
          await _stopPlaceReporting();
        result = {'active': reportingActive};
        notifyListeners();
      } else {
        status = 'unsupported';
        result = {};
      }
    } on PlatformException catch (error) {
      status = error.code.contains('permission') ? 'denied' : 'unavailable';
      result = {};
    } catch (_) {
      status = 'failed';
      result = {};
    }
    _send({
      'type': 'execution.result',
      'id': _uuid.v4(),
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'body_id': _receipt!['body_id'],
      if (request['doll_id'] != null) 'doll_id': request['doll_id'],
      'correlation_id': request['id'],
      'payload': {
        'execution_id': payload['execution_id'],
        'status': status,
        'result': result,
      },
    });
  }

  Future<void> sendChat(String value) async {
    if (state != LinkState.coreAuthenticated ||
        value.trim().isEmpty ||
        _sessionId == null ||
        _dollId == null)
      return;
    final id = _uuid.v4();
    messages.add(ChatLine(value.trim(), true));
    notifyListeners();
    _send(
      mobileChatInteraction(
        sessionId: _sessionId!,
        eventId: id,
        dollId: _dollId!,
        textValue: value.trim(),
        timestamp: DateTime.now(),
      ),
    );
  }

  Future<void> savePlace(String name, double radius) async {
    final location = Map<String, dynamic>.from(
      await platform.invokeMethod('currentLocation') as Map,
    );
    savedPlace = SavedPlace(
      id: _uuid.v4(),
      name: name,
      latitude: (location['latitude'] as num).toDouble(),
      longitude: (location['longitude'] as num).toDouble(),
      radiusMeters: radius,
    );
    await storage.write(
      key: 'location.place',
      value: jsonEncode(savedPlace!.toJson()),
    );
    if (state == LinkState.coreAuthenticated) _advertiseCapabilities();
    notifyListeners();
  }

  Future<void> _startPlaceReporting() async {
    if (savedPlace == null) throw StateError('No saved place');
    _locationSub ??= locationEvents.receiveBroadcastStream().listen(
      (event) => _observePlace(Map<String, dynamic>.from(event as Map)),
    );
    await platform.invokeMethod('startLocationObservations');
  }

  Future<void> _stopPlaceReporting() async {
    await platform.invokeMethod('stopLocationObservations');
    await _locationSub?.cancel();
    _locationSub = null;
    _wasInside = null;
  }

  void _observePlace(Map<String, dynamic> location) {
    final p = savedPlace!;
    final lat = (location['latitude'] as num).toDouble();
    final lon = (location['longitude'] as num).toDouble();
    final distance = _distanceMeters(lat, lon, p.latitude, p.longitude);
    final inside = distance <= p.radiusMeters;
    if (_wasInside != null && inside != _wasInside) {
      final eventID = _uuid.v4();
      final frame = <String, dynamic>{
        'version': 1,
        'type': 'body.sensor.observation',
        'id': eventID,
        'body_id': _receipt!['body_id'],
        'sensor': 'location.place',
        'deduplication_id': eventID,
        'payload': {
          'place_id': p.id,
          'place_name': p.name,
          'transition': inside ? 'enter' : 'exit',
          'observed_at': location['observedAt'],
          'accuracy_meters': location['accuracyMeters'],
          'latitude': lat,
          'longitude': lon,
          'saved_place_center': {
            'latitude': p.latitude,
            'longitude': p.longitude,
          },
        },
      };
      _pendingGeo[eventID] = frame;
      unawaited(_persistThenSendGeo(frame));
    }
    _wasInside = inside;
  }

  double _distanceMeters(double a, double b, double c, double d) {
    const r = 6371000.0;
    final p1 = a * pi / 180,
        p2 = c * pi / 180,
        dp = (c - a) * pi / 180,
        dl = (d - b) * pi / 180;
    final h =
        sin(dp / 2) * sin(dp / 2) +
        cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2);
    return r * 2 * atan2(sqrt(h), sqrt(1 - h));
  }

  void _advertiseCapabilities() => _send({
    'type': 'body.capabilities',
    'id': _uuid.v4(),
    'timestamp': DateTime.now().toUtc().toIso8601String(),
    'body_id': _receipt!['body_id'],
    'payload': {
      'capabilities': [
        {
          'id': 'location.current',
          'operations': ['read'],
          'available': true,
        },
        {
          'id': 'location.place',
          'operations': ['set_reporting'],
          'available': savedPlace != null,
        },
      ],
    },
  });

  Future<void> _savePendingGeo() => storage.write(
    key: 'location.pending',
    value: jsonEncode(_pendingGeo.values.toList()),
  );
  Future<void> _persistThenSendGeo(Map<String, dynamic> frame) async {
    await _savePendingGeo();
    _send(frame);
    _scheduleGeoRetry();
  }

  void _flushGeo() {
    for (final frame in _pendingGeo.values) {
      _send(frame);
    }
    _scheduleGeoRetry();
  }

  void _scheduleGeoRetry() {
    _geoRetry?.cancel();
    if (_pendingGeo.isNotEmpty)
      _geoRetry = Timer(const Duration(seconds: 15), _flushGeo);
  }

  Future<void> _onTunnelState(dynamic value) async {
    if (value == 'down' && _receipt != null) {
      _tunnelIsUp = false;
      await _cancelReconnectAndCloseSocket();
      _sessionId = null;
      state = LinkState.paired;
      statusDetail = 'Tunnel offline';
      notifyListeners();
    } else if (value == 'up' && _receipt != null && _socket == null) {
      _tunnelIsUp = true;
      _explicitDisconnect = false;
      state = LinkState.tunnelUp;
      statusDetail = 'Tunnel up';
      notifyListeners();
      await _openDollLink();
    }
  }

  void _send(Map<String, dynamic> value) {
    if (state == LinkState.coreAuthenticated ||
        value['type'].toString().startsWith('body.auth') ||
        value['type'] == 'body.capabilities' ||
        value['type'] == 'session.create')
      _socket?.sink.add(jsonEncode(value));
  }

  Future<void> _linkLost(WebSocketChannel? failedSocket) async {
    if (failedSocket == null || _socket != failedSocket) return;
    final oldSocket = _socket;
    _socket = null;
    await _socketSub?.cancel();
    _socketSub = null;
    await oldSocket?.sink.close();
    _sessionId = null;
    if (_receipt != null) {
      state = _tunnelIsUp ? LinkState.tunnelUp : LinkState.paired;
      statusDetail = 'Doll Link offline';
      notifyListeners();
    }
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_tunnelIsUp || _explicitDisconnect || _reconnectTimer != null) return;
    const delays = [1, 2, 4, 8, 15, 30];
    final delay = delays[min(_reconnectAttempt, delays.length - 1)];
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delay), () {
      _reconnectTimer = null;
      unawaited(_openDollLink());
    });
  }

  Future<void> _cancelReconnectAndCloseSocket() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _socketSub?.cancel();
    _socketSub = null;
    final socket = _socket;
    _socket = null;
    await socket?.sink.close();
  }

  Future<void> disconnect({bool keepPaired = true}) async {
    _explicitDisconnect = true;
    _tunnelIsUp = false;
    await _cancelReconnectAndCloseSocket();
    _sessionId = null;
    await platform.invokeMethod('tunnelDown').catchError((_) => null);
    if (keepPaired && _receipt != null) {
      state = LinkState.paired;
      statusDetail = 'Paired';
    }
    notifyListeners();
  }
}
