// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'package:get/get_utils/src/platform/platform.dart';
import 'package:http_proxy/http_proxy.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:system_network_proxy/system_network_proxy.dart';

import 'string_uril.dart';
import 'windows_proxy.dart';

typedef SystemProxyResolver = ProxyConfig? Function(Uri target);

Future<SystemProxyResolver> createSystemProxyResolver() async {
  if (Platform.isWindows) {
    return (target) => WindowsProxySettings.read().resolve(target);
  }
  String address = '';
  if (GetPlatform.isDesktop) {
    SystemNetworkProxy.init();
    address = await SystemNetworkProxy.getProxyServer();
  } else if (GetPlatform.isMobile) {
    final proxy = await HttpProxy.createHttpProxy();
    if (!isEmptyOrNull(proxy.host) && !isEmptyOrNull(proxy.port)) {
      address = '${proxy.host}:${proxy.port}';
    }
  }
  return (_) => address.trim().isEmpty
      ? null
      : ProxyConfig(type: ProxyType.http, address: address);
}
