// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/translation/translation_client.dart';
import 'package:jhentai/src/translation/translation_settings.dart';
import 'package:jhentai/src/utils/windows_proxy.dart';

void main() {
  const multi = 'http=127.0.0.1:18981;https=127.0.0.1:18981';
  const exemptions = '<local>;localhost;127.*;[::1]';
  final remote = Uri.parse('https://example.org/file');
  test('Windows protocol list becomes one usable PAC entry per target', () {
    const settings =
        WindowsProxySettings(enabled: true, server: multi, bypass: exemptions);
    for (final u in [remote, remote.replace(scheme: 'http')]) {
      final config = settings.resolve(u);
      expect(config!.type, ProxyType.http);
      expect(config.address, '127.0.0.1:18981');
      expect(
          ProxyConfig.toFindProxy(config)(u), 'PROXY 127.0.0.1:18981; DIRECT');
    }
    for (final name in [
      'localhost',
      'intranet',
      '127.0.0.1',
      '127.0.5.1',
      '[::1]'
    ]) {
      expect(settings.resolve(Uri.parse('http://$name:8080/data')), isNull);
    }
    expect(settings.resolve(Uri.parse('http://a.localhost:8080/')), isNotNull);
  });
  test('per-protocol rules, IPv6, disabled proxy, SOCKS and invalid entries',
      () {
    const config = WindowsProxySettings(
        enabled: true,
        server:
            ' socks=127.0.0.1:10808 ; HTTPS = [::1]:9001 ; http=host:8080 ');
    expect(config.resolve(remote)!.address, '[::1]:9001');
    expect(
        config.resolve(remote.replace(scheme: 'http'))!.address, 'host:8080');
    expect(
        const WindowsProxySettings(enabled: true, server: 'socks=host:1080')
            .resolve(remote)!
            .type,
        ProxyType.socks5);
    expect(
        const WindowsProxySettings(enabled: true, server: 'socks4://[::1]:1081')
            .resolve(remote)!
            .type,
        ProxyType.socks4);
    expect(
        const WindowsProxySettings(enabled: true, server: 'http=host:8080')
            .resolve(remote),
        isNull);
    expect(
        const WindowsProxySettings(enabled: false, server: multi)
            .resolve(remote),
        isNull);
    for (final bad in [
      '',
      'wrong:abc',
      'host:0',
      'host:65536',
      'wrong:',
      'http=',
      'x@y:1',
      'host/path',
      'a b:80',
      'http=host:1;https=wrong:abc'
    ]) {
      expect(WindowsProxySettings(enabled: true, server: bad).resolve(remote),
          isNull,
          reason: bad);
    }
  });
  test(
      'bypass matches host wildcards, ports and schemes without widening domains',
      () {
    const settings = WindowsProxySettings(
        enabled: true,
        server: 'proxy:8080',
        bypass: '*.Example.ORG;https://svc.net:443;[::1]:3128');
    expect(settings.resolve(Uri.parse('https://a.example.org')), isNull);
    expect(settings.resolve(Uri.parse('https://axexample.org')), isNotNull);
    expect(settings.resolve(Uri.parse('https://svc.net')), isNull);
    expect(settings.resolve(Uri.parse('https://svc.net:444')), isNotNull);
    expect(settings.resolve(Uri.parse('http://svc.net:443')), isNotNull);
    expect(settings.resolve(Uri.parse('https://[::1]:3128')), isNull);
  });
  test(
      'shared client and archive route refresh without restarting or leaking the server list',
      () async {
    final original = HttpOverrides.current;
    final old = networkSetting;
    networkSetting = NetworkSetting();
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = TranslationClient();
    addTearDown(() async {
      client.dispose();
      HttpOverrides.global = original;
      networkSetting = old;
      await origin.close(force: true);
      await proxy.close(force: true);
    });
    void serve(HttpServer server, String id) {
      server.listen((req) async {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'data': [
            {'id': id}
          ]
        }));
        await req.response.close();
      });
    }

    serve(origin, 'direct');
    serve(proxy, 'proxied');
    final base = 'http://127.0.0.1:${origin.port}/v1';
    final options = TranslationSettings(apiKey: 'fixture', baseUrl: base);
    final dest = Uri.parse(base);
    final raw = 'http=127.0.0.1:${proxy.port};https=127.0.0.1:18981';
    var settings = WindowsProxySettings(enabled: true, server: raw);
    final reader = EHRequest();
    await reader.initProxy(resolveSystem: (url) => settings.resolve(url));
    expect(reader.currentProxyConfig(remote)!.address, '127.0.0.1:18981');
    expect(reader.currentProxyConfig(dest)!.address, '127.0.0.1:${proxy.port}');
    expect(await client.models(options), ['proxied']);
    settings =
        WindowsProxySettings(enabled: true, server: raw, bypass: exemptions);
    expect(reader.currentProxyConfig(dest), isNull);
    expect(await client.models(options), ['direct']);
    settings = WindowsProxySettings(enabled: false, server: raw);
    expect(reader.findProxy(remote), 'DIRECT');
    networkSetting.proxyType.value = JProxyType.socks5;
    networkSetting.proxyAddress.value = '127.0.0.1:10808';
    expect(reader.findProxy(remote), 'SOCKS5 127.0.0.1:10808; DIRECT');
    networkSetting.proxyType.value = JProxyType.direct;
    expect(reader.findProxy(remote), 'DIRECT');
  });
}
