import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:gvboard/common/dialog.dart';
import 'package:gvboard/ui/icons/icons.dart';
import 'package:gvboard/ui/ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Schemes the built-in WebView itself handles; anything else is handed to
/// the system (Alipay, WeChat, ...) when a page redirects to it.
const _internalSchemes = {
  'http', 'https', 'file', 'about', 'data', 'blob', 'javascript',
};

/// Resolves the app a custom scheme targets, for friendlier prompts.
String _externalAppNameOf(String url) {
  final scheme = Uri.tryParse(url)?.scheme.toLowerCase();
  if (scheme == 'alipays' || scheme == 'alipay') return '支付宝';
  if (scheme == 'weixin' || scheme == 'wechat') return '微信';
  return '支付宝/微信';
}

/// Opens [url] outside the app; on failure keeps whatever page the WebView
/// shows (it may carry the payable QR code) and explains how to use it.
Future<void> _launchExternalOrNotify(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme.isEmpty) return;
  var launched = false;
  try {
    launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Exception {
    launched = false;
  }
  if (launched) return;
  await dialogs.showCommonDialog(
    child: _PayJumpFailDialog(appName: _externalAppNameOf(url)),
  );
}

class _PayJumpFailDialog extends StatelessWidget {
  const _PayJumpFailDialog({required this.appName});

  final String appName;

  @override
  Widget build(BuildContext context) {
    return CommonDialog(
      title: '无法唤起$appName',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('我知道了'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Text('未能跳转到$appName，请使用当前页面中的二维码完成支付。'),
          const Text('方法一：使用其他设备直接扫描二维码完成支付。'),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '方法二：截图保存二维码，打开$appName的扫一扫，点击 '),
                const WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 3),
                    child: GlyphIcon(AppGlyphs.photos, size: 16),
                  ),
                ),
                const TextSpan(text: ' 或“相册”图标，在相册中选择刚才截图保存的二维码。'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class InternalBrowserPage extends StatefulWidget {
  const InternalBrowserPage({
    required this.url,
    this.title = '支付页面',
    super.key,
  });

  final String url;
  final String title;

  static Future<void> open(
    BuildContext context,
    String url, {
    String title = '支付页面',
  }) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      throw const FormatException('网页地址无效');
    }
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      return _openDesktop(url, title);
    }
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InternalBrowserPage(url: url, title: title),
      ),
    );
  }

  static Future<void> _openDesktop(String url, String title) async {
    final webview = await WebviewWindow.create(
      configuration: CreateConfiguration(
        title: title,
        windowWidth: 1100,
        windowHeight: 760,
      ),
    );
    // Redirects to apps (alipays://, weixin://, ...) cannot load inside the
    // WebView; ignore them so the page stays put and hand them to the system.
    await webview.setOnUrlRequestCallback((rawUrl) {
      final scheme = Uri.tryParse(rawUrl)?.scheme.toLowerCase();
      if (scheme == null || _internalSchemes.contains(scheme)) return true;
      unawaited(_launchExternalOrNotify(rawUrl));
      return false;
    });
    await webview.launch(url);
  }

  @override
  State<InternalBrowserPage> createState() => _InternalBrowserPageState();
}

class _InternalBrowserPageState extends State<InternalBrowserPage> {
  late final WebViewController _controller;
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onNavigationRequest: (request) {
            final scheme = Uri.tryParse(request.url)?.scheme.toLowerCase();
            if (scheme == null || _internalSchemes.contains(scheme)) {
              return NavigationDecision.navigate;
            }
            // Leave the current page (it may carry the payable QR code) and
            // let the system open the app the scheme targets.
            unawaited(_launchExternalOrNotify(request.url));
            return NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
  }

  @override
  Widget build(BuildContext context) {
    return CommonScaffold(
      title: widget.title,
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: '刷新',
          onPressed: _controller.reload,
        ),
      ],
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
        ],
      ),
    );
  }
}
