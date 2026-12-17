/// The window an addon's web page opens in: a traffic camera beside the
/// radar, a stream, a county's road-closure page.
///
/// Two ways, because there is no one web view that works everywhere this
/// app runs:
///
/// * **Windows and Linux** get a real window of its own (WebView2,
///   WebKitGTK) through `desktop_webview_window`. That is the point on a
///   desktop: drag the camera onto the second monitor and keep the radar
///   full-screen. Its title bar is drawn by the plugin and always shows the
///   host, whatever the page calls itself.
/// * **Android** gets a panel floating over the map (the system WebView,
///   through `webview_flutter`), which can be dragged and resized and
///   carries its own host line.
///
/// Where neither can show the page — no WebView2 runtime on an old Windows
/// 10, or a plain-`http` page on Android, which blocks unencrypted traffic
/// in apps and which we are not going to relax for every request the app
/// makes — it goes to the system browser instead, and says so.
///
/// Either way the page is a stranger's code in a sandbox: no message
/// handler is registered with it, it never sees the app's files, and
/// [AddonPage.allows] decides every navigation it makes.
library;

import 'dart:async';

import 'package:desktop_webview_window/desktop_webview_window.dart' as dww;
import 'package:flutter/foundation.dart' show debugPrint, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;
import 'package:webview_flutter/webview_flutter.dart' as wv;

import '../data/addon_pages.dart';
import '../data/user_files.dart';
import 'wx_theme.dart';

/// Open [page] the best way this platform can. Only ever called from a tap.
Future<void> openAddonPage(
  BuildContext context,
  AddonPage page, {
  required String title,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      if (!page.isFile && !page.encrypted) {
        await _openInBrowser(
          page,
          messenger,
          why: 'Android does not load unencrypted (http) pages inside apps, '
              'so ${page.where} opened in your browser',
        );
        return;
      }
      if (!context.mounted) return;
      _FloatingPage.show(context, page, title);
    case TargetPlatform.windows || TargetPlatform.linux:
      await _openDesktopWindow(page, title, messenger);
    default:
      await _openInBrowser(page, messenger);
  }
}

Future<void> _openDesktopWindow(
  AddonPage page,
  String title,
  ScaffoldMessengerState? messenger,
) async {
  try {
    if (!await dww.WebviewWindow.isWebviewAvailable()) {
      await _openInBrowser(
        page,
        messenger,
        why: 'The WebView2 runtime is not installed, so the page opened in '
            'your browser',
      );
      return;
    }
    final view = await dww.WebviewWindow.create(
      configuration: dww.CreateConfiguration(
        windowWidth: 960,
        windowHeight: 600,
        title: title,
        titleBar: const dww.TitleBarOptions(showHost: true),
        windows: dww.WindowsWebviewOptions(
          // The default is beside the executable, which under Program
          // Files is read-only and makes creation fail.
          userDataFolder: webviewDataDir().path,
          // A camera page has no business with the microphone, and a
          // prompt in a radar app would only confuse.
          denyCameraAndMicrophone: true,
        ),
      ),
    );
    await view.setOnUrlRequestCallback(page.allows);
    await view.launch(page.uri.toString());
  } catch (e) {
    debugPrint('web window: $e');
    await _openInBrowser(
      page,
      messenger,
      why: 'The page window could not open here, so it opened in your browser',
    );
  }
}

Future<void> _openInBrowser(
  AddonPage page,
  ScaffoldMessengerState? messenger, {
  String? why,
}) async {
  var ok = false;
  try {
    ok = await launchUrl(page.uri, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('open in browser: $e');
  }
  messenger?.showSnackBar(SnackBar(
    content: Text(ok
        ? (why ?? 'Opened ${page.where} in your browser')
        : 'Could not open ${page.uri}'),
  ));
}

/// The Android page panel: over the map, movable, resizable, one at a time.
class _FloatingPage extends StatefulWidget {
  const _FloatingPage({
    required this.page,
    required this.title,
    required this.onClose,
  });

  final AddonPage page;
  final String title;
  final VoidCallback onClose;

  static OverlayEntry? _open;

  /// One panel at a time. A second camera replaces the first rather than
  /// stacking web views a phone has no room or memory for.
  static void show(BuildContext context, AddonPage page, String title) {
    _open?.remove();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _FloatingPage(
        page: page,
        title: title,
        onClose: () {
          entry.remove();
          if (identical(_open, entry)) _open = null;
        },
      ),
    );
    _open = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  @override
  State<_FloatingPage> createState() => _FloatingPageState();
}

class _FloatingPageState extends State<_FloatingPage> {
  late final wv.WebViewController _web;
  Rect? _box;
  late Uri _shown = widget.page.uri;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _web = wv.WebViewController()
      // Camera viewers and video players are scripts. They run in the
      // WebView's own sandbox; no JavaScript channel is added, so the page
      // has nothing in the app to talk to.
      ..setJavaScriptMode(wv.JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(wv.NavigationDelegate(
        onNavigationRequest: (r) => widget.page.allows(r.url)
            ? wv.NavigationDecision.navigate
            : wv.NavigationDecision.prevent,
        onUrlChange: (c) {
          final u = Uri.tryParse(c.url ?? '');
          if (u != null && mounted) setState(() => _shown = u);
        },
        onPageStarted: (_) {
          if (mounted) setState(() => _loading = true);
        },
        onPageFinished: (_) {
          if (mounted) setState(() => _loading = false);
        },
      ));
    if (widget.page.isFile) {
      _web.loadFile(widget.page.uri.toFilePath());
    } else {
      _web.loadRequest(widget.page.uri);
    }
  }

  /// Where the panel starts: most of the screen's width, the lower part of
  /// it, leaving the top of the map — and the storm — in view.
  Rect _initial(Size screen, EdgeInsets pad) {
    final w = (screen.width - 16).clamp(200.0, 720.0);
    final h = (screen.height * 0.45).clamp(180.0, 520.0);
    return Rect.fromLTWH(
      (screen.width - w) / 2,
      screen.height - h - pad.bottom - 12,
      w,
      h,
    );
  }

  Rect _clamp(Rect r, Size screen, EdgeInsets pad) {
    final w = r.width.clamp(200.0, screen.width);
    final h = r.height.clamp(140.0, screen.height - pad.top);
    final x = r.left.clamp(0.0, screen.width - w);
    final y = r.top.clamp(pad.top, screen.height - h);
    return Rect.fromLTWH(x, y, w, h);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final screen = mq.size;
    final pad = mq.padding;
    final box = _clamp(_box ?? _initial(screen, pad), screen, pad);
    final secure = _shown.scheme == 'https';
    final local = _shown.scheme == 'file';
    final host = local ? 'file in this addon' : _shown.host;
    return Positioned.fromRect(
      rect: box,
      child: Material(
        color: Wx.bg1,
        elevation: 8,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: Wx.lineBright),
          borderRadius: BorderRadius.circular(6),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (d) =>
                  setState(() => _box = box.shift(d.delta)),
              child: SizedBox(
                height: 40,
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Icon(
                      local
                          ? Icons.folder_outlined
                          : secure
                              ? Icons.lock_outline
                              : Icons.lock_open,
                      size: 16,
                      color: secure || local ? Wx.textDim : Wx.warn,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Wx.label,
                          ),
                          // The host, not the page's own title: that is
                          // whatever its author wanted it to say.
                          Text(
                            secure || local ? host : '$host · not encrypted',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Wx.mono.copyWith(
                              fontSize: 10.5,
                              color: secure || local ? Wx.textDim : Wx.warn,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Reload',
                      icon: Icon(
                        _loading ? Icons.hourglass_top : Icons.refresh,
                        size: 18,
                      ),
                      onPressed: () => _web.reload(),
                    ),
                    if (!local)
                      IconButton(
                        tooltip: 'Open in browser',
                        icon: const Icon(Icons.open_in_new, size: 18),
                        onPressed: () => launchUrl(
                          _shown,
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: wv.WebViewWidget(controller: _web)),
                  // Bottom-right corner: drag to resize.
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: (d) => setState(() => _box = Rect.fromLTWH(
                            box.left,
                            box.top,
                            box.width + d.delta.dx,
                            box.height + d.delta.dy,
                          )),
                      child: Container(
                        width: Wx.minTouch,
                        height: Wx.minTouch,
                        alignment: Alignment.bottomRight,
                        child: Icon(
                          Icons.open_in_full,
                          size: 14,
                          color: Wx.textDim,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The button a place or feature sheet shows when it has a page: what it
/// opens and where from, so the host is seen before the tap, not after.
class OpenPageButton extends StatelessWidget {
  const OpenPageButton({
    super.key,
    required this.page,
    required this.onOpen,
  });

  final AddonPage page;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final plain = !page.isFile && !page.encrypted;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.open_in_browser, size: 16),
            label: const Text('Open page'),
            onPressed: onOpen,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              plain ? '${page.where} · not encrypted' : page.where,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Wx.mono.copyWith(color: plain ? Wx.warn : Wx.textDim),
            ),
          ),
        ],
      ),
    );
  }
}
