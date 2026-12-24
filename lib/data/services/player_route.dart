import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

// Pure Dart (no Flutter) so `tool/probe_streams.dart` uses the same routes.
//
// Dart's Socket.connect prefers IPv4 (`staggeredLookup`), which on shared
// carrier NATs YouTube frequently turns away with LOGIN_REQUIRED. Trying IPv6
// first avoids those shared IPv4 addresses when IPv6 is reachable.

class _RouteClient {
  _RouteClient(this.dio);

  final Dio dio;
  int inFlight = 0;
  bool retired = false;
  bool hasAnswered = false;
  bool closed = false;
}

/// One network route (`ipv6` or `ipv4`) for sending InnerTube player requests.
class PlayerRoute {
  PlayerRoute(this.name, this._create) : _ownsDio = true;

  /// Wraps a caller-owned [Dio] without ever closing or replacing it.
  PlayerRoute.fixed(this.name, Dio dio)
      : _create = (() => dio),
        _current = _RouteClient(dio),
        _ownsDio = false;

  final String name;
  final Dio Function() _create;
  final bool _ownsDio;
  _RouteClient? _current;
  final List<_RouteClient> _retired = [];

  _RouteClient _acquire() => _current ??= _RouteClient(_create());

  /// Lazily creates the route's [Dio] and reuses it until [renew] or [close].
  Dio get dio => _acquire().dio;

  /// Runs [action] on the current client while keeping it open until [action]
  /// finishes, even if [renew] is called concurrently.
  Future<T> use<T>(
    Future<T> Function(
      Dio dio, {
      required bool reused,
      required void Function() markAnswered,
      required void Function() renewThis,
    }) action,
  ) async {
    final client = _acquire();
    final reused = client.hasAnswered;
    client.inFlight++;
    try {
      return await action(
        client.dio,
        reused: reused,
        markAnswered: () {
          client.hasAnswered = true;
        },
        renewThis: () => _retire(client),
      );
    } finally {
      client.inFlight--;
      if (client.retired && client.inFlight == 0) {
        _closeClient(client);
      }
    }
  }

  void _retire(_RouteClient client) {
    if (!_ownsDio || client.closed) return;
    if (identical(_current, client)) {
      _current = null;
    }
    if (client.retired) return;
    client.retired = true;
    if (client.inFlight == 0) {
      _closeClient(client);
    } else {
      _retired.add(client);
    }
  }

  void _closeClient(_RouteClient client, {bool force = false}) {
    if (client.closed) return;
    client.closed = true;
    _retired.remove(client);
    client.dio.close(force: force);
  }

  /// Retires the current [Dio] so the next question opens a fresh connection;
  /// any running questions finish on the old client before it is closed.
  void renew() {
    final current = _current;
    if (current != null) _retire(current);
  }

  /// Closes the route's [Dio] clients permanently when the owner is disposed.
  void close() {
    if (!_ownsDio) return;
    final current = _current;
    _current = null;
    if (current != null) _closeClient(current, force: true);
    for (final client in List<_RouteClient>.of(_retired)) {
      _closeClient(client, force: true);
    }
    _retired.clear();
  }
}

Future<ConnectionTask<Socket>> _connectByFamily(
  Uri url,
  String? proxyHost,
  int? proxyPort, {
  required InternetAddressType type,
}) async {
  final host = proxyHost ?? url.host;
  final port = proxyPort ?? url.port;
  final useTls = proxyHost == null && url.scheme == 'https';
  final addresses = await InternetAddress.lookup(host, type: type);
  if (addresses.isEmpty) {
    throw SocketException('No ${type.name} address for $host');
  }
  if (addresses.length == 1) {
    return useTls
        ? SecureSocket.startConnect(addresses.first, port)
        : Socket.startConnect(addresses.first, port);
  }

  var cancelled = false;
  ConnectionTask<Socket>? active;
  final completer = Completer<Socket>();

  Future<void> connectNext() async {
    Object? lastError;
    for (final addr in addresses) {
      if (cancelled) {
        if (!completer.isCompleted) {
          completer.completeError(
            const SocketException('Connection attempt cancelled'),
          );
        }
        return;
      }
      try {
        final task = useTls
            ? await SecureSocket.startConnect(addr, port)
            : await Socket.startConnect(addr, port);
        active = task;
        if (cancelled) {
          task.cancel();
          if (!completer.isCompleted) {
            completer.completeError(
              const SocketException('Connection attempt cancelled'),
            );
          }
          return;
        }
        final sock = await task.socket;
        if (cancelled) {
          sock.destroy();
          if (!completer.isCompleted) {
            completer.completeError(
              const SocketException('Connection attempt cancelled'),
            );
          }
          return;
        }
        if (!completer.isCompleted) completer.complete(sock);
        return;
      } catch (e) {
        lastError = e;
      }
    }
    if (!completer.isCompleted) {
      completer.completeError(
        lastError ?? SocketException('Could not connect to $host'),
      );
    }
  }

  unawaited(connectNext());
  return ConnectionTask.fromSocket(
    completer.future,
    () {
      cancelled = true;
      active?.cancel();
      if (!completer.isCompleted) {
        completer.completeError(
          const SocketException('Connection attempt cancelled'),
        );
      }
    },
  );
}

Dio _createFamilyDio(
  InternetAddressType type, {
  required Duration connectTimeout,
  required Duration receiveTimeout,
}) {
  final dio = Dio(
    BaseOptions(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
    ),
  );
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () {
      final client = HttpClient()..connectionTimeout = connectTimeout;
      client.connectionFactory = (url, proxyHost, proxyPort) =>
          _connectByFamily(url, proxyHost, proxyPort, type: type);
      return client;
    },
  );
  return dio;
}

/// Default player routes: IPv6 first (3 s connect / 5 s receive timeout), then
/// IPv4 (10 s connect / 12 s receive timeout).
List<PlayerRoute> defaultPlayerRoutes() => [
      PlayerRoute(
        'ipv6',
        () => _createFamilyDio(
          InternetAddressType.IPv6,
          connectTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 5),
        ),
      ),
      PlayerRoute(
        'ipv4',
        () => _createFamilyDio(
          InternetAddressType.IPv4,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 12),
        ),
      ),
    ];
