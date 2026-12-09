/// The flat, dense chrome the workspace is built out of.
///
/// The old UI floated rounded translucent cards over the map. That reads as a
/// phone app: it spends screen space on padding and corner radius, and every
/// control is one popup menu deep. A radar workstation wants the opposite —
/// thin solid strips docked to the edges, square corners, small type, and the
/// products you switch between constantly sitting on screen as one click.
///
/// Everything here is deliberately plain: no ripples, no shadows, no
/// elevation. Buttons are [GestureDetector]s with a hover tint rather than
/// [InkWell]s, both because the ink splash is the single most "Material"
/// thing on screen and because it frees these widgets from needing a
/// [Material] ancestor.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

/// The colours a theme may change. Everything else in [Wx] — bar heights,
/// hit boxes, the station-plot pair — is layout or meaning, not look, and
/// stays put whatever theme is active.
///
/// The field names are the keys an addon theme uses (see docs/addons.md), so
/// renaming one here breaks every theme file that sets it.
class WxPalette {
  const WxPalette({
    required this.bg0,
    required this.bg1,
    required this.bg2,
    required this.bg3,
    required this.line,
    required this.lineBright,
    required this.text,
    required this.textDim,
    required this.textFaint,
    required this.accent,
    required this.warn,
    required this.danger,
    required this.good,
  });

  final Color bg0;
  final Color bg1;
  final Color bg2;
  final Color bg3;
  final Color line;
  final Color lineBright;
  final Color text;
  final Color textDim;
  final Color textFaint;
  final Color accent;
  final Color warn;
  final Color danger;
  final Color good;

  /// The built-in look: one family, dark-blue-black through slate, so the
  /// chrome recedes and the radar image is the only saturated thing on
  /// screen.
  static const standard = WxPalette(
    bg0: Color(0xFF0D1014),
    bg1: Color(0xFF191D23),
    bg2: Color(0xFF232830),
    bg3: Color(0xFF2E343E),
    line: Color(0xFF333A44),
    lineBright: Color(0xFF4A5462),
    text: Color(0xFFC8CDD4),
    textDim: Color(0xFF7C848F),
    textFaint: Color(0xFF565D67),
    accent: Color(0xFF3FA7E0),
    warn: Color(0xFFE0A03F),
    danger: Color(0xFFE05B4A),
    good: Color(0xFF6FBF73),
  );

  /// The keys a theme file may set, in the order the docs list them.
  static const keys = [
    'bg0', 'bg1', 'bg2', 'bg3', 'line', 'lineBright', //
    'text', 'textDim', 'textFaint', 'accent', 'warn', 'danger', 'good',
  ];

  /// This palette with any of [overrides] applied, by key. Unknown keys are
  /// ignored here; the addon loader is what reports them, since it knows
  /// which file they came from.
  WxPalette merge(Map<String, Color> overrides) {
    Color pick(String k, Color d) => overrides[k] ?? d;
    return WxPalette(
      bg0: pick('bg0', bg0),
      bg1: pick('bg1', bg1),
      bg2: pick('bg2', bg2),
      bg3: pick('bg3', bg3),
      line: pick('line', line),
      lineBright: pick('lineBright', lineBright),
      text: pick('text', text),
      textDim: pick('textDim', textDim),
      textFaint: pick('textFaint', textFaint),
      accent: pick('accent', accent),
      warn: pick('warn', warn),
      danger: pick('danger', danger),
      good: pick('good', good),
    );
  }

  /// The selection fill: the accent, mostly transparent.
  Color get accentFill => accent.withValues(alpha: 0.2);
}

/// Bumped whenever [Wx.apply] installs a new palette, so the app root can
/// rebuild everything that read the old one.
final wxPaletteGeneration = ValueNotifier<int>(0);

/// The workspace palette.
///
/// Getters over the active [WxPalette] rather than constants, so an addon
/// theme can change them. This is still the only place a colour is defined —
/// a theme changes what these getters return, it does not add a second place
/// to look.
abstract final class Wx {
  static WxPalette _p = WxPalette.standard;

  /// The palette in use.
  static WxPalette get palette => _p;

  /// Install [p] and tell the app root to repaint. A no-op when it is
  /// already the one in use, so re-applying on every shared notify is free.
  static void apply(WxPalette p) {
    if (identical(p, _p)) return;
    _p = p;
    wxPaletteGeneration.value++;
  }

  /// Map background, and the void behind the panes.
  static Color get bg0 => _p.bg0;

  /// Chrome strips: menu bar, product bar, status bar.
  static Color get bg1 => _p.bg1;

  /// Raised controls sitting on a strip, and menu surfaces.
  static Color get bg2 => _p.bg2;

  /// Hover.
  static Color get bg3 => _p.bg3;

  /// Hairlines between strips and between panes.
  static Color get line => _p.line;

  /// The focused pane's border.
  static Color get lineBright => _p.lineBright;

  static Color get text => _p.text;
  static Color get textDim => _p.textDim;
  static Color get textFaint => _p.textFaint;

  /// Selection and "this is on".
  static Color get accent => _p.accent;
  static Color get accentFill => _p.accentFill;

  static Color get warn => _p.warn;
  static Color get danger => _p.danger;
  static Color get good => _p.good;

  /// Chrome strip heights. Tight on purpose — every pixel here is a pixel
  /// not showing weather.
  static const barH = 30.0;
  static const statusH = 24.0;

  /// Whether the app is being driven by a finger rather than a pointer.
  ///
  /// The platform rather than the screen size: a phone held sideways is as
  /// wide as a small laptop window and still needs finger-sized controls.
  static bool get touch => switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.fuchsia =>
          true,
        _ => false,
      };

  /// The strip heights actually used. On a phone the 30 and 24 pixel strips
  /// put the loop's play and step buttons well under a fingertip, so they
  /// grow there; with a mouse they stay tight.
  static double get bar => touch ? 40.0 : barH;
  static double get status => touch ? 36.0 : statusH;

  /// Narrowest a button may be under a finger, for the same reason.
  static double get buttonMinWidth => touch ? 40.0 : 0.0;

  /// Smallest square a finger is expected to hit. Material asks for 48 and
  /// Apple for 44; this is the floor anything tappable on the map is checked
  /// against, not a target to design down to.
  static const minTouch = 32.0;

  /// Station plots: temperature above, dewpoint below.
  ///
  /// The same two colours the sounding screen uses for its temperature and
  /// dewpoint traces, so the pairing means one thing across the app rather
  /// than being relearned per screen. Not themable for that reason: they are
  /// data colours, not chrome.
  static const obsTemp = Color(0xFFFF5252);
  static const obsDewpoint = Color(0xFF69F0AE);

  /// A station that has gone quiet. Drawn dim rather than dropped — a gap in
  /// the network is information, and showing nothing looks identical to there
  /// being nothing there.
  static Color get obsStale => textFaint;

  /// The tap box around a station plot. Two numbers stacked need more room
  /// than a radar dot, and there are far more of them, so this is the height
  /// of the text rather than a square.
  static const obsHit = minTouch;

  /// The tap box around a radar site, and the dot drawn in the middle of it.
  ///
  /// They are deliberately different numbers. Two hundred sites are on the
  /// map at once, so the dot has to stay small enough to read the weather
  /// through, while the box it claims for taps does not have to be small at
  /// all — it is invisible. The box is capped rather than maximised because
  /// neighbouring sites are only about 30 pixels apart by zoom 4, and a
  /// bigger one would start taking its neighbours' taps.
  static const siteHit = minTouch;
  static const siteDot = 10.0;

  static TextStyle get label => TextStyle(
        fontSize: 11.5,
        height: 1.1,
        color: text,
        letterSpacing: 0.2,
      );

  static TextStyle get labelDim => TextStyle(
        fontSize: 11.5,
        height: 1.1,
        color: textDim,
        letterSpacing: 0.2,
      );

  /// Numbers that update in place — timestamps, ranges, readouts. Tabular so
  /// they stop jittering as the digits change.
  static TextStyle get mono => TextStyle(
        fontSize: 11.5,
        height: 1.1,
        color: text,
        letterSpacing: 0.2,
        fontFeatures: [FontFeature.tabularFigures()],
      );

  /// Section headings inside menus.
  static TextStyle get heading => TextStyle(
        fontSize: 10,
        height: 1.1,
        color: textFaint,
        letterSpacing: 0.9,
        fontWeight: FontWeight.w600,
      );
}

ThemeData wxTheme() {
  final scheme = ColorScheme.dark(
    primary: Wx.accent,
    secondary: Wx.accent,
    surface: Wx.bg1,
    onSurface: Wx.text,
    error: Wx.danger,
  );
  return ThemeData(
    brightness: Brightness.dark,
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: Wx.bg0,
    canvasColor: Wx.bg1,
    dividerColor: Wx.line,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    textTheme: TextTheme(
      bodyMedium: Wx.label,
      bodySmall: Wx.labelDim,
      labelLarge: Wx.label,
    ),
    iconTheme: IconThemeData(size: 16, color: Wx.text),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      textStyle: TextStyle(fontSize: 11, color: Wx.text),
      decoration: BoxDecoration(
        color: Wx.bg2,
        border: Border.all(color: Wx.line),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Wx.bg2,
      elevation: 0,
      textStyle: Wx.label,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: Wx.line),
        borderRadius: BorderRadius.zero,
      ),
    ),
    // The sheets that survive from the old UI (alert detail, storm cells)
    // get square corners so they match the rest.
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: Wx.bg1,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: Wx.line),
        borderRadius: BorderRadius.zero,
      ),
    ),
    // Not const: [SliderComponentShape.noOverlay] is a static final, not a
    // constant. The overlay is the pressed-state halo, which is the one
    // remaining bit of Material bloom on an otherwise flat control.
    sliderTheme: SliderThemeData(
      trackHeight: 2,
      activeTrackColor: Wx.accent,
      inactiveTrackColor: Wx.line,
      thumbColor: Wx.accent,
      overlayShape: SliderComponentShape.noOverlay,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: Wx.accent,
      linearTrackColor: Colors.transparent,
    ),
  );
}

/// A docked chrome strip. [top]/[bottom] pick which edge gets the hairline,
/// so stacked bars never draw a double-thickness rule between them.
///
/// [leading] scrolls horizontally when it does not fit; [trailing] is pinned
/// to the right and always visible. The scroll is what makes these bars
/// survive a phone in portrait, where the buttons alone are wider than the
/// screen — the previous toolbar wrapped onto extra lines for the same
/// reason, which a fixed-height strip cannot do.
class WxBar extends StatelessWidget {
  const WxBar({
    super.key,
    required this.leading,
    this.trailing = const [],
    this.height,
    this.top = false,
    this.bottom = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 4),
  });

  final List<Widget> leading;
  final List<Widget> trailing;

  /// Defaults to [Wx.bar].
  final double? height;
  final bool top;
  final bool bottom;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height ?? Wx.bar,
      padding: padding,
      decoration: BoxDecoration(
        color: Wx.bg1,
        border: Border(
          top: top ? BorderSide(color: Wx.line) : BorderSide.none,
          bottom: bottom ? BorderSide(color: Wx.line) : BorderSide.none,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            // Fades the last few pixels so a bar that has more to show reads
            // as scrollable rather than broken — a label chopped mid-word at
            // a hard edge looks like a layout bug. Sized in pixels rather
            // than a fraction so a wide bar, where the fade falls on empty
            // background, is left alone.
            child: ShaderMask(
              shaderCallback: (rect) {
                final fade = (14 / rect.width).clamp(0.0, 0.4);
                return LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: const [Colors.black, Colors.black, Colors.transparent],
                  stops: [0, 1 - fade, 1],
                ).createShader(rect);
              },
              blendMode: BlendMode.dstIn,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                // Dragging a toolbar is not a gesture anyone reaches for, but
                // it must not eat the trackpad/wheel scroll either — this
                // only moves when the content genuinely overflows.
                child: Row(children: leading),
              ),
            ),
          ),
          ...trailing,
        ],
      ),
    );
  }
}

/// 1px vertical rule for grouping controls inside a [WxBar].
class WxSep extends StatelessWidget {
  const WxSep({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 1,
        height: 16,
        margin: const EdgeInsets.symmetric(horizontal: 5),
        color: Wx.line,
      );
}

/// A flat square button. Set [active] for a control that is currently on —
/// it fills with the accent and grows an accent underline, which is legible
/// at a glance across four panes' worth of chrome.
class WxButton extends StatefulWidget {
  const WxButton({
    super.key,
    this.label,
    this.icon,
    this.onTap,
    this.active = false,
    this.tooltip,
    this.color,
    this.minWidth = 0,
    this.dense = false,
    this.height,
  });

  final String? label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool active;
  final String? tooltip;

  /// Overrides the foreground colour — for state that means something beyond
  /// on/off, like a stale-data warning.
  final Color? color;
  final double minWidth;
  final bool dense;

  /// Matched to the bar the button sits in, so the active underline lands on
  /// the strip's bottom edge instead of floating inside it. Defaults to
  /// [Wx.bar].
  final double? height;

  @override
  State<WxButton> createState() => _WxButtonState();
}

class _WxButtonState extends State<WxButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    // Disabled dims, it does not overrule. A control that is switched on but
    // momentarily unavailable — the loop still armed while a single-frame
    // product is up — has to keep reading as on, or the only way to find out
    // is to enable it again and watch what happens.
    final base = widget.color ?? (widget.active ? Wx.accent : Wx.text);
    final fg = enabled
        ? base
        : (widget.active ? base.withValues(alpha: 0.45) : Wx.textFaint);
    final pad = widget.dense ? 5.0 : 8.0;

    Widget content = Container(
      height: widget.height ?? Wx.bar,
      constraints: BoxConstraints(
        minWidth: math.max(widget.minWidth, Wx.buttonMinWidth),
      ),
      padding: EdgeInsets.symmetric(horizontal: pad),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: widget.active
            ? Wx.accentFill
            : (_hover && enabled ? Wx.bg3 : Colors.transparent),
        border: Border(
          bottom: BorderSide(
            color: widget.active ? Wx.accent : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.icon != null)
            Icon(widget.icon, size: widget.dense ? 15 : 16, color: fg),
          if (widget.icon != null && widget.label != null)
            const SizedBox(width: 5),
          if (widget.label != null)
            Text(
              widget.label!,
              style: Wx.label.copyWith(
                color: fg,
                fontWeight: widget.active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
        ],
      ),
    );

    if (widget.tooltip != null) {
      content = Tooltip(
        message: widget.tooltip!,
        // Named below instead, so a screen reader says it once.
        excludeFromSemantics: true,
        child: content,
      );
    }

    // A bare GestureDetector is invisible to TalkBack and desktop screen
    // readers: they found a tap target with no name and no role. This gives
    // it both, naming icon-only buttons by their tooltip, and says whether a
    // toggle is on.
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      selected: widget.active,
      label: widget.label ?? widget.tooltip,
      tooltip: widget.label != null ? widget.tooltip : null,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: content,
        ),
      ),
    );
  }
}

/// A dropdown styled to match [WxButton]. Used for the things that genuinely
/// belong behind a menu — sites, layers, tools — rather than the products,
/// which are on the bar itself.
class WxMenu<T> extends StatelessWidget {
  const WxMenu({
    super.key,
    required this.itemBuilder,
    required this.onSelected,
    this.label,
    this.icon,
    this.tooltip,
    this.active = false,
    this.caret = true,
    this.color,
    this.height,
  });

  final List<PopupMenuEntry<T>> Function(BuildContext) itemBuilder;
  final void Function(T) onSelected;
  final String? label;
  final IconData? icon;
  final String? tooltip;
  final bool active;
  final bool caret;
  final Color? color;

  /// Defaults to [Wx.bar].
  final double? height;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      tooltip: tooltip ?? '',
      position: PopupMenuPosition.under,
      onSelected: onSelected,
      itemBuilder: itemBuilder,
      padding: EdgeInsets.zero,
      // The tooltip is switched off above (Material's default would say "Show
      // menu" over every one), so an icon-only menu takes its name from here.
      child: Semantics(
        label: label == null ? tooltip : null,
        child: _WxMenuFace(
        label: label,
        icon: icon,
        active: active,
        caret: caret,
          color: color,
          height: height,
        ),
      ),
    );
  }
}

class _WxMenuFace extends StatefulWidget {
  const _WxMenuFace({
    this.label,
    this.icon,
    this.active = false,
    this.caret = true,
    this.color,
    this.height,
  });

  final String? label;
  final IconData? icon;
  final bool active;
  final bool caret;
  final Color? color;
  final double? height;

  @override
  State<_WxMenuFace> createState() => _WxMenuFaceState();
}

class _WxMenuFaceState extends State<_WxMenuFace> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final fg = widget.color ?? (widget.active ? Wx.accent : Wx.text);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Container(
        height: widget.height ?? Wx.bar,
        constraints: BoxConstraints(minWidth: Wx.buttonMinWidth),
        padding: const EdgeInsets.symmetric(horizontal: 7),
        alignment: Alignment.center,
        color: _hover ? Wx.bg3 : Colors.transparent,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.icon != null) Icon(widget.icon, size: 16, color: fg),
            if (widget.icon != null && widget.label != null)
              const SizedBox(width: 5),
            if (widget.label != null)
              Text(widget.label!, style: Wx.label.copyWith(color: fg)),
            if (widget.caret)
              Icon(Icons.arrow_drop_down, size: 15, color: Wx.textDim),
          ],
        ),
      ),
    );
  }
}

/// A dim all-caps heading inside a menu.
PopupMenuEntry<T> wxMenuHeading<T>(String text) => PopupMenuItem<T>(
      enabled: false,
      height: 22,
      child: Text(text, style: Wx.heading),
    );

/// One menu row: an optional tick column, a fixed-width code column, then the
/// name. The code column is what makes a long product list scannable —
/// REF/VEL/ZDR line up instead of hiding at the end of ragged labels.
PopupMenuItem<T> wxMenuItem<T>({
  required T value,
  required String label,
  String? code,
  bool checked = false,
  bool showCheck = true,
  bool enabled = true,
  Color? color,
}) {
  return PopupMenuItem<T>(
    value: value,
    enabled: enabled,
    height: 30,
    child: Row(
      children: [
        if (showCheck)
          SizedBox(
            width: 18,
            child: checked
                ? Icon(Icons.check, size: 13, color: Wx.accent)
                : null,
          ),
        if (code != null)
          SizedBox(
            width: 42,
            child: Text(
              code,
              style: Wx.label.copyWith(
                color: checked ? Wx.accent : Wx.textDim,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        Expanded(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: Wx.label.copyWith(
              color: color ?? (enabled ? Wx.text : Wx.textFaint),
            ),
          ),
        ),
      ],
    ),
  );
}

/// A small square status chip for the strips — replay, stale, error counts.
class WxChip extends StatelessWidget {
  const WxChip({
    super.key,
    required this.text,
    this.color,
    this.icon,
  });

  final String text;

  /// Defaults to [Wx.textDim] of whichever theme is active when it builds.
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? Wx.textDim;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 3),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 3),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 10,
              height: 1.1,
              color: color,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}
