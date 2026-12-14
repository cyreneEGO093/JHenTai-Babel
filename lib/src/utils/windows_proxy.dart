// SPDX-License-Identifier: GPL-3.0-only
import 'package:j_downloader/j_downloader.dart';
import 'package:win32_registry/win32_registry.dart';

/// Read the current user's manual Internet Settings synchronously when
/// HttpClient asks for a route. No polling, shell commands or cached addresses.
class WindowsProxySettings {
  static const _path =
      r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  final bool enabled;
  final String server;
  final String bypass;

  const WindowsProxySettings(
      {required this.enabled, this.server = '', this.bypass = ''});

  static WindowsProxySettings read() {
    const disabled = WindowsProxySettings(enabled: false);
    try {
      final key = Registry.openPath(RegistryHive.currentUser, path: _path);
      try {
        if (key.getValueAsInt('ProxyEnable') != 1) {
          return disabled;
        }
        return WindowsProxySettings(
          enabled: true,
          server: key.getValueAsString('ProxyServer') ?? '',
          bypass: key.getValueAsString('ProxyOverride') ?? '',
        );
      } finally {
        key.close();
      }
    } catch (_) {
      // Never include registry values or proxy credentials in logs.
      return disabled;
    }
  }

  ProxyConfig? resolve(Uri target) {
    if (!enabled ||
        server.trim().isEmpty ||
        target.host.isEmpty ||
        _bypasses(target)) {
      return null;
    }
    final scheme = switch (target.scheme) {
      'ws' => 'http',
      'wss' => 'https',
      _ => target.scheme,
    };
    ProxyConfig? common;
    ProxyConfig? socks;
    for (final raw in server.split(';')) {
      final entry = raw.trim();
      final equals = entry.indexOf('=');
      if (equals == -1) {
        common ??= _endpoint(entry, ProxyType.http);
        continue;
      }
      final key = entry.substring(0, equals).trim().toLowerCase();
      final address = entry.substring(equals + 1).trim();
      if (key == scheme) {
        // The key selects the destination protocol. HTTPS normally uses
        // CONNECT through the same HTTP proxy as plain HTTP.
        final specific = _endpoint(address, ProxyType.http);
        if (specific != null) {
          return specific;
        }
      } else if (key == 'socks' || key == 'socks5' || key == 'socks4') {
        socks ??= _endpoint(
            address, key == 'socks4' ? ProxyType.socks4 : ProxyType.socks5);
      }
    }
    return common ?? socks;
  }

  static ProxyConfig? _endpoint(String raw, ProxyType defaultType) {
    if (raw.isEmpty || raw.contains(RegExp(r'[\s@;=\\?#]'))) {
      return null;
    }
    // A scheme-less URI normalizes an explicit :0 to "no port".
    // Validate the original numeric port before applying any defaults.
    final portSuffix = RegExp(r':([0-9]+)/?$').firstMatch(raw);
    if (portSuffix != null && (int.tryParse(portSuffix[1]!) ?? 0) == 0) {
      return null;
    }
    final hasProtocol = raw.contains('://');
    final uri = Uri.tryParse(hasProtocol ? raw : '//$raw');
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      return null;
    }
    final type = switch (uri.scheme) {
      '' => defaultType,
      'http' => ProxyType.http,
      'socks' || 'socks5' => ProxyType.socks5,
      'socks4' => ProxyType.socks4,
      _ => null,
    };
    if (type == null || raw.endsWith(':') || uri.host.contains('%')) {
      return null;
    }
    final port = uri.hasPort ? uri.port : (type == ProxyType.http ? 80 : 1080);
    if (port < 1 || port > 65535) {
      return null;
    }
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return ProxyConfig(type: type, address: '$host:$port');
  }

  bool _bypasses(Uri target) {
    final host = target.host.toLowerCase();
    final literal = host.contains(':') ? '[$host]' : host;
    for (final raw in bypass.split(';')) {
      var pattern = raw.trim().toLowerCase();
      if (pattern.isEmpty) {
        continue;
      }
      if (pattern == '<local>') {
        if (!host.contains('.') && !host.contains(':')) {
          return true;
        }
        continue;
      }
      final separator = pattern.indexOf('://');
      if (separator != -1) {
        if (pattern.substring(0, separator) != target.scheme) {
          continue;
        }
        pattern = pattern.substring(separator + 3);
      }
      if (pattern == host || pattern == literal) {
        return true;
      }
      final expression =
          RegExp('^' + pattern.split('*').map(RegExp.escape).join('.*') + r'$');
      if (expression.hasMatch(literal) ||
          expression.hasMatch('$literal:${target.port}')) {
        return true;
      }
    }
    return false;
  }
}
