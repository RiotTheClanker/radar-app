/// Web pages an addon item can open: a traffic camera, a stream, a county's
/// road-closure page, a chase team's own dashboard.
///
/// An addon is data, and this keeps it that way. The addon only names a
/// page; the page opens in a browser window the app owns, only when someone
/// taps the button for it, and nothing in the page can reach back into the
/// app. What may be named, and where a page may then go, is decided here so
/// the rules sit in one place with their tests, not in the UI.
library;

/// A page an addon item opens.
class AddonPage {
  const AddonPage._(this.uri, {this.root});

  /// The page: `http(s)://…`, or `file://…` for a page inside an addon.
  final Uri uri;

  /// For a file page, the addon folder it may move around in. A local page
  /// linking to its own `cams.html` is fine; one linking to
  /// `file:///home/…/.ssh/` is not something an addon gets to show.
  final String? root;

  bool get isFile => uri.scheme == 'file';

  /// Sent in the clear. Worth saying before someone types a camera's
  /// password into it on a motel's wifi.
  bool get encrypted => uri.scheme == 'https';

  /// What to show as where the page is from, since the page's own title is
  /// whatever its author wanted it to say.
  String get where => isFile
      ? 'file in this addon'
      : uri.hasPort
          ? '${uri.host}:${uri.port}'
          : uri.host;

  /// A web page, or null if [raw] is not one this app will open.
  ///
  /// Only `http` and `https`, with a host and no `user:password@` — the
  /// part before an `@` is the classic way to make `https://bank.com@evil`
  /// read as the bank. `localhost` and LAN addresses are fine: a camera on
  /// the shop's network or a page served from the chase laptop is exactly
  /// the "local" a radar app wants.
  static AddonPage? web(String raw) {
    final u = Uri.tryParse(raw.trim());
    if (u == null ||
        !(u.scheme == 'http' || u.scheme == 'https') ||
        u.host.isEmpty ||
        u.userInfo.isNotEmpty) {
      return null;
    }
    return AddonPage._(u);
  }

  /// A page inside an addon folder. [path] has already been held inside
  /// [root] by the manifest loader, which refuses `..` and absolute paths.
  ///
  /// Both are absolute. Going through a `file:` URI drops any `.` and `..`
  /// left in them by a relative addons path, so the root and the paths a
  /// page navigates to are compared in the same form.
  static AddonPage file(String path, String root) {
    final w = _isWindowsPath(path);
    return AddonPage._(
      Uri.file(path, windows: w),
      root: _normalDir(Uri.directory(root, windows: w).toFilePath(windows: w)),
    );
  }

  /// Whether a page that opened as this one may go on to [target].
  ///
  /// Asked before every top-level navigation, link clicks and redirects
  /// included. The web may go anywhere on the web — a camera page linking to
  /// the DOT's map is ordinary browsing — but never to a local file, and a
  /// local page may only reach files in its own addon. Every other scheme
  /// (`javascript:`, `data:`, `intent:`, `mailto:`, custom app schemes) is
  /// refused: none of them is a page, and several are ways out of the
  /// window into other apps.
  bool allows(String target) {
    final t = Uri.tryParse(target);
    if (t == null) return false;
    if (t.scheme == 'http' || t.scheme == 'https') {
      return t.host.isNotEmpty;
    }
    // Pages build iframes and players from it, and it loads nothing.
    if (target == 'about:blank') return true;
    if (t.scheme == 'file') {
      final r = root;
      if (r == null) return false;
      final String path;
      try {
        path = t.toFilePath(windows: _isWindowsPath(r));
      } catch (_) {
        return false;
      }
      final p = _normalDir(path);
      if (p.split('/').contains('..')) return false;
      return p.startsWith('$r/');
    }
    return false;
  }

  @override
  bool operator ==(Object other) =>
      other is AddonPage && other.uri == uri && other.root == root;

  @override
  int get hashCode => Object.hash(uri, root);

  @override
  String toString() => 'AddonPage($uri)';
}

bool _isWindowsPath(String p) => RegExp(r'^[A-Za-z]:[\\/]').hasMatch(p);

/// Forward slashes, no trailing one, and on Windows one case — so a
/// prefix test means what it looks like.
String _normalDir(String p) {
  var s = p.replaceAll('\\', '/');
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return _isWindowsPath(p) ? s.toLowerCase() : s;
}

final _placeholder = RegExp(r'\{([^{}\s]+)\}');

/// Whether [template] has `{key}` placeholders to fill.
bool isPageTemplate(String template) => _placeholder.hasMatch(template);

/// A problem with [template] as written, or null if it is usable.
String? pageTemplateProblem(String template) {
  final stripped = template.replaceAll(_placeholder, '');
  if (stripped.contains('{') || stripped.contains('}')) {
    return 'has an unmatched "{" or "}"';
  }
  return null;
}

/// [template] with each `{key}` replaced by that field of the item, or null
/// if any field it names is missing or empty — an item with no camera id has
/// no camera page, rather than a link to `…/cam/`.
///
/// Values are percent-encoded: a camera called "I-70 & Fifth" must not turn
/// into a second query parameter. The one exception is a template that is
/// nothing but `{key}`, which takes the field as the whole link, for feeds
/// that already carry a full URL per feature.
String? fillPageTemplate(String template, Map<String, Object?> fields) {
  final whole = _placeholder.matchAsPrefix(template);
  if (whole != null && whole.end == template.length) {
    return _field(fields, whole.group(1)!);
  }
  var missing = false;
  final out = template.replaceAllMapped(_placeholder, (m) {
    final v = _field(fields, m.group(1)!);
    if (v == null) {
      missing = true;
      return '';
    }
    return Uri.encodeComponent(v);
  });
  return missing ? null : out;
}

String? _field(Map<String, Object?> fields, String key) {
  var v = fields[key];
  if (v == null) {
    // CSV headers and GeoJSON properties come in whatever case the export
    // used; `{ID}` against a column called `id` is the same field.
    final lower = key.toLowerCase();
    for (final e in fields.entries) {
      if (e.key.toLowerCase() == lower) {
        v = e.value;
        break;
      }
    }
  }
  if (v is! String && v is! num && v is! bool) return null;
  final s = '$v'.trim();
  return s.isEmpty ? null : s;
}

/// The page for one item from a group- or overlay-level `page`.
///
/// A filled-in template is held to web pages only. Its values come from the
/// data — for a live overlay, a feed on someone else's server — and that is
/// not something to let pick a file on this device.
AddonPage? pageFromTemplate(String template, Map<String, Object?> fields) {
  final filled = fillPageTemplate(template, fields);
  return filled == null ? null : AddonPage.web(filled);
}
