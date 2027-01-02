// The address of the rules file gives access to it, so no error or log entry may
// have it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zenmanage/zenmanage.dart';

const _path = '/private-part/rules.json?key=private-key';

/// Keeps everything that is logged, of any level.
class _AllLogger implements ZenmanageLogger {
  final List<String> entries = [];

  void _add(String message, Map<String, Object?>? metadata) =>
      entries.add('$message $metadata');

  @override
  void debug(String message, [Map<String, Object?>? metadata]) =>
      _add(message, metadata);
  @override
  void info(String message, [Map<String, Object?>? metadata]) =>
      _add(message, metadata);
  @override
  void warn(String message, [Map<String, Object?>? metadata]) =>
      _add(message, metadata);
  @override
  void error(String message, [Map<String, Object?>? metadata]) =>
      _add(message, metadata);
}

void main() {
  late _AllLogger logger;

  setUp(() => logger = _AllLogger());

  Future<ApiException> failureWith(http.Client Function() httpClient) =>
      http.runWithClient(
        () async {
          final zenmanage = Zenmanage(
            ConfigBuilder.create()
                .withEnvironmentToken('mob_test')
                .withLogger(logger)
                .build(),
          );
          try {
            await zenmanage.initialize();
          } on ApiException catch (error) {
            return error;
          }
          fail('the load worked');
        },
        httpClient,
      );

  void expectNoAddress(ApiException error) {
    expect(logger.entries, isNotEmpty);
    for (final text in [
      error.message,
      '$error',
      '${error.originalError}',
      if (error.originalError case http.ClientException(:final uri)) '$uri',
      if (error.originalError case FormatException(:final source)) '$source',
      ...logger.entries,
    ]) {
      expect(text, isNot(contains('private')));
    }
  }

  http.Response metadata(String cdn) => http.Response(
        jsonEncode({
          'data': {'cdn': cdn, 'path': _path},
        }),
        200,
      );

  for (final (name, fail, reason) in <(String, Object Function(Uri), String)>[
    (
      'an HTTP error with the address',
      (url) => http.ClientException('Connection closed', url),
      'Connection closed',
    ),
    (
      'an HTTP error with the address in its message',
      (url) => http.ClientException('Could not get $url'),
      'Could not get',
    ),
    (
      'another error with the address',
      (url) => HttpException('Connection reset', uri: url),
      'Connection reset',
    ),
    (
      'an error with only the path',
      (url) => StateError('No answer for ${url.path}'),
      'No answer for',
    ),
  ]) {
    test('$name names the host only', () async {
      final error = await failureWith(
        () => MockClient((request) async {
          if (request.url.path == '/v1/flag-json') {
            return metadata('https://cdn.test');
          }
          throw fail(request.url);
        }),
      );

      expectNoAddress(error);
      expect(error.message, contains(reason));
      expect(error.message, contains('(host: cdn.test)'));
    });
  }

  test('a refused connection keeps its reason', () async {
    final error = await failureWith(
      () => _RealCdnClient(metadata('http://127.0.0.1:1')),
    );

    expectNoAddress(error);
    expect(error.message, contains('Connection refused'));
    expect(error.message, contains('(host: 127.0.0.1)'));
  });

  test('an address that is not valid is not quoted', () async {
    final error = await failureWith(
      () => MockClient((_) async => metadata('https://cdn.test:port')),
    );

    expectNoAddress(error);
    expect(error.message, contains('FormatException'));
  });

  test('metadata that is cut off is not quoted', () async {
    final error = await failureWith(
      () => MockClient(
        (_) async => http.Response('{"data":{"path":"$_path', 200),
      ),
    );

    expectNoAddress(error);
    expect(error.message, contains('FormatException'));
  });

  test('an error before there is an address keeps the original', () async {
    final original = http.ClientException(
      'Connection closed',
      Uri.parse('https://api.zenmanage.com/v1/flag-json'),
    );
    final error =
        await failureWith(() => MockClient((_) async => throw original));

    expect(error.originalError, same(original));
    expect(error.message, contains('(host: api.zenmanage.com)'));
  });
}

/// Answers the metadata request, and really sends the other one.
class _RealCdnClient extends http.BaseClient {
  _RealCdnClient(this._metadata);

  final http.Response _metadata;
  final http.Client _real = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path != '/v1/flag-json') return _real.send(request);
    return http.StreamedResponse(
      Stream.value(_metadata.bodyBytes),
      _metadata.statusCode,
    );
  }
}
