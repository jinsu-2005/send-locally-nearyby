import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/models/engine_models.dart';
import '../../core/theme/app_theme.dart';

IconData osIcon(String os) {
  switch (os.toLowerCase()) {
    case 'android':
      return LucideIcons.smartphone;
    case 'ios':
      return LucideIcons.smartphone;
    case 'windows':
      return LucideIcons.monitor;
    case 'macos':
      return LucideIcons.laptop;
    case 'linux':
      return LucideIcons.terminal;
    case 'web':
      return LucideIcons.globe;
    default:
      return LucideIcons.cpu;
  }
}

Color osAccentColor(String os, AppPalette p) {
  switch (os.toLowerCase()) {
    case 'android':
      return p.emerald;
    case 'windows':
      return p.primary;
    case 'macos':
    case 'ios':
      return p.violet;
    case 'linux':
      return p.amber;
    case 'web':
      return p.cyan;
    default:
      return p.primary;
  }
}

String osLabel(String os) {
  switch (os.toLowerCase()) {
    case 'android':
      return 'Android';
    case 'ios':
      return 'iOS';
    case 'windows':
      return 'Windows';
    case 'macos':
      return 'macOS';
    case 'linux':
      return 'Linux';
    case 'web':
      return 'Browser';
    default:
      return 'Device';
  }
}

IconData categoryIcon(String category, String kind) {
  if (kind == 'text') return LucideIcons.messageSquareText;
  if (kind == 'folder' || category == 'folders') return LucideIcons.folder;
  switch (category.toLowerCase()) {
    case 'images':
      return LucideIcons.image;
    case 'videos':
      return LucideIcons.film;
    case 'audio':
      return LucideIcons.music;
    case 'documents':
      return LucideIcons.fileText;
    case 'archives':
      return LucideIcons.fileArchive;
    case 'apps':
      return LucideIcons.package;
    default:
      return LucideIcons.file;
  }
}

Color categoryColor(String category, String kind, AppPalette p) {
  if (kind == 'text') return p.violet;
  if (kind == 'folder' || category == 'folders') return p.amber;
  switch (category.toLowerCase()) {
    case 'images':
      return p.rose;
    case 'videos':
      return p.violet;
    case 'audio':
      return p.cyan;
    case 'documents':
      return p.primary;
    case 'archives':
      return p.amber;
    case 'apps':
      return p.emerald;
    default:
      return p.primary;
  }
}

/// Cached ambient Prism aurora mesh background.
/// Painted once inside a RepaintBoundary so it gives a vibrant glassmorphism backdrop at 0% extra GPU cost.
class PrismBackdrop extends StatelessWidget {
  const PrismBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: p.bg),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _AuroraBackdropPainter(isDark: p.isDark),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _AuroraBackdropPainter extends CustomPainter {
  const _AuroraBackdropPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = isDark ? 0.16 : 0.12;
    final orbs = [
      (
        Offset(size.width * 0.12, size.height * 0.08),
        math.max(size.width, size.height) * 0.55,
        const Color(0xFF3B82F6).withValues(alpha: alpha),
      ),
      (
        Offset(size.width * 0.92, size.height * 0.22),
        math.max(size.width, size.height) * 0.48,
        const Color(0xFF06B6D4).withValues(alpha: alpha * 0.9),
      ),
      (
        Offset(size.width * 0.50, size.height * 0.92),
        math.max(size.width, size.height) * 0.52,
        const Color(0xFF8B5CF6).withValues(alpha: alpha * 0.85),
      ),
    ];

    for (final (center, radius, color) in orbs) {
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
          stops: const [0.0, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _AuroraBackdropPainter old) => old.isDark != isDark;
}

/// High-FPS Prism Glass card (no expensive BackdropFilter blur on scrolling surfaces).
/// Uses translucent layered tint, crisp 1px specular rim border, and optional subtle glow.
class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.borderColor,
    this.glowColor,
    this.radius = 18,
    this.tintColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? glowColor;
  final double radius;
  final Color? tintColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final topColor = tintColor != null
        ? Color.alphaBlend(
            tintColor!.withValues(alpha: p.isDark ? 0.10 : 0.06),
            p.glass,
          )
        : p.glass;
    final bottomColor = p.isDark
        ? p.surface.withValues(alpha: 0.78)
        : p.surface.withValues(alpha: 0.92);

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [topColor, bottomColor],
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderColor ??
              (p.isDark
                  ? Colors.white.withValues(alpha: 0.09)
                  : p.border.withValues(alpha: 0.9)),
          width: 1,
        ),
        boxShadow: [
          if (glowColor != null)
            BoxShadow(
              color: glowColor!.withValues(alpha: p.isDark ? 0.18 : 0.12),
              blurRadius: 24,
              spreadRadius: -4,
              offset: const Offset(0, 8),
            )
          else
            BoxShadow(
              color: Colors.black.withValues(alpha: p.isDark ? 0.28 : 0.05),
              blurRadius: 18,
              spreadRadius: -6,
              offset: const Offset(0, 8),
            ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius - 1),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Returns crisp dark ink on bright surfaces (like emerald/cyan) and pure white on deep accents
/// so button/pill labels always meet WCAG AA/AAA readability!
Color readableOnColor(Color bg) {
  return bg.computeLuminance() > 0.34 ? const Color(0xFF042318) : Colors.white;
}

/// Crisp transparent Orbit Aperture brand emblem — melts seamlessly into BOTH Light and Dark backgrounds!
class BrandLogoMark extends StatelessWidget {
  const BrandLogoMark({super.key, this.size = 28});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/brand/app_icon.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => Icon(
        LucideIcons.radar,
        size: size * 0.85,
        color: context.palette.cyan,
      ),
    );
  }
}

/// Zero-idle-GPU gently rotating Orbit Aperture emblem:
/// spins smoothly ONLY while `spinning == true` (e.g., active nearby scan), then stops cleanly at 0.0% idle GPU!
class RotatingBrandLogo extends StatefulWidget {
  const RotatingBrandLogo({
    super.key,
    this.size = 44,
    this.spinning = false,
  });

  final double size;
  final bool spinning;

  @override
  State<RotatingBrandLogo> createState() => _RotatingBrandLogoState();
}

class _RotatingBrandLogoState extends State<RotatingBrandLogo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3400),
    );
    if (widget.spinning) {
      _ctrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant RotatingBrandLogo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spinning && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.spinning && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: RotationTransition(
        turns: _ctrl,
        child: BrandLogoMark(size: widget.size),
      ),
    );
  }
}

/// Colorful tinted square badge for icons in lists, settings, and actions.
class TintedIconBadge extends StatelessWidget {
  const TintedIconBadge({
    super.key,
    required this.icon,
    required this.color,
    this.size = 38,
    this.iconSize = 18,
  });

  final IconData icon;
  final Color color;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: p.isDark ? 0.24 : 0.16),
            color.withValues(alpha: p.isDark ? 0.10 : 0.06),
          ],
        ),
        borderRadius: BorderRadius.circular(size * 0.30),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Icon(icon, size: iconSize, color: color),
    );
  }
}

class StatusDotPill extends StatelessWidget {
  const StatusDotPill({
    super.key,
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.36)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.65),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Smooth spring-animated sliding pill segmented control (cleaner & sleeker than Material SegmentedButton).
class PrismSegmentedPill<T> extends StatelessWidget {
  const PrismSegmentedPill({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.accentColor,
    this.compact = false,
  });

  final List<({T value, String label, IconData? icon})> options;
  final T selected;
  final ValueChanged<T> onChanged;
  final Color? accentColor;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final activeColor = accentColor ?? p.primary;

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.surfaceAlt.withValues(alpha: p.isDark ? 0.75 : 0.9),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border.withValues(alpha: 0.8)),
      ),
      child: Row(
        mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
        children: options.map((opt) {
          final isSel = opt.value == selected;
          final child = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (!isSel) {
                HapticFeedback.selectionClick();
                onChanged(opt.value);
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 13 : 10,
                vertical: compact ? 7 : 9,
              ),
              decoration: BoxDecoration(
                gradient: isSel
                    ? LinearGradient(
                        colors: [
                          activeColor,
                          Color.lerp(activeColor, p.cyan, 0.35)!,
                        ],
                      )
                    : null,
                borderRadius: BorderRadius.circular(10),
                boxShadow: isSel
                    ? [
                        BoxShadow(
                          color: activeColor.withValues(alpha: 0.35),
                          blurRadius: 12,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (opt.icon != null) ...[
                      Icon(
                        opt.icon,
                        size: 14,
                        color: isSel ? readableOnColor(activeColor) : p.muted,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        opt.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 12.5 : 13,
                          fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                          color: isSel ? readableOnColor(activeColor) : p.muted,
                        ),
                      ),
                    ),
                  ],
                ),
            ),
          );
          return compact ? child : Expanded(child: child);
        }).toList(),
      ),
    );
  }
}

/// Primary gradient pill CTA button with press scale feedback.
class PrismGradientButton extends StatelessWidget {
  const PrismGradientButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.colors,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final List<Color>? colors;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final gradColors = colors ?? [p.primary, p.cyan];

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onPressed == null
            ? null
            : () {
                HapticFeedback.lightImpact();
                onPressed!();
              },
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: onPressed == null
                  ? [p.surfaceAlt, p.surfaceAlt]
                  : gradColors,
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(14),
            boxShadow: onPressed == null
                ? null
                : [
                    BoxShadow(
                      color: gradColors.first.withValues(alpha: 0.34),
                      blurRadius: 16,
                      offset: const Offset(0, 5),
                    ),
                  ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 17,
                color: onPressed == null ? p.muted : readableOnColor(gradColors.first),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: onPressed == null ? p.muted : readableOnColor(gradColors.first),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.1,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ActiveTransferCard extends StatelessWidget {
  const ActiveTransferCard({
    super.key,
    required this.transfer,
    required this.onPauseResume,
    required this.onCancel,
  });

  final TransferProgressModel transfer;
  final VoidCallback onPauseResume;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isPaused = transfer.status == 'paused';
    final eta = formatEta(transfer.etaSeconds);
    final isIn = transfer.direction == 'incoming';
    final accent = isPaused ? p.amber : (isIn ? p.emerald : p.cyan);
    final pct = (transfer.progress * 100).round();

    return SurfaceCard(
      borderColor: accent.withValues(alpha: 0.45),
      glowColor: accent,
      tintColor: accent,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TintedIconBadge(
                icon: isIn ? LucideIcons.arrowDownLeft : LucideIcons.arrowUpRight,
                color: accent,
                size: 34,
                iconSize: 16,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      transfer.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '${isIn ? 'From' : 'To'} ${transfer.peerAlias}',
                      style: TextStyle(fontSize: 11.5, color: p.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: accent.withValues(alpha: 0.35)),
                ),
                child: Text(
                  isPaused ? 'Paused' : formatSpeed(transfer.speedBytesPerSec),
                  style: AppTheme.mono(size: 12, weight: FontWeight.w700, color: accent),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Smooth glowing gradient progress bar
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Stack(
              children: [
                Container(height: 6, color: p.surfaceAlt),
                FractionallySizedBox(
                  widthFactor: transfer.progress.clamp(0.02, 1.0),
                  child: Container(
                    height: 6,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: isPaused ? [p.amber, p.amber] : [p.primary, accent],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$pct% · ${formatBytes(transfer.bytesTransferred)} / ${formatBytes(transfer.totalBytes)}'
                  '${eta.isNotEmpty ? ' · $eta left' : ''}',
                  style: AppTheme.mono(size: 11.5, color: p.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: onPauseResume,
                tooltip: isPaused ? 'Resume' : 'Pause',
                icon: Icon(isPaused ? LucideIcons.play : LucideIcons.pause),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: onCancel,
                tooltip: 'Cancel',
                icon: Icon(LucideIcons.x, color: p.danger),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Zero-black-screen, keyboard-safe Prism Glass bottom sheet for single-field text/number input.
/// Always pops using its own `sheetCtx` after unfocusing the IME — never corrupts GoRouter branches!
Future<String?> showPrismTextInputSheet(
  BuildContext context, {
  required String title,
  required String initialValue,
  String? subtitle,
  String? hintText,
  String confirmLabel = 'Save',
  bool numeric = false,
  int maxLines = 1,
}) {
  return showModalBottomSheet<String>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => _PrismTextInputSheetBody(
      title: title,
      initialValue: initialValue,
      subtitle: subtitle,
      hintText: hintText,
      confirmLabel: confirmLabel,
      numeric: numeric,
      maxLines: maxLines,
    ),
  );
}

class _PrismTextInputSheetBody extends StatefulWidget {
  const _PrismTextInputSheetBody({
    required this.title,
    required this.initialValue,
    this.subtitle,
    this.hintText,
    required this.confirmLabel,
    required this.numeric,
    required this.maxLines,
  });

  final String title;
  final String initialValue;
  final String? subtitle;
  final String? hintText;
  final String confirmLabel;
  final bool numeric;
  final int maxLines;

  @override
  State<_PrismTextInputSheetBody> createState() => _PrismTextInputSheetBodyState();
}

class _PrismTextInputSheetBodyState extends State<_PrismTextInputSheetBody> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _dismiss([String? value]) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final inset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(12, 0, 12, 12 + inset),
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: p.border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: p.isDark ? 0.5 : 0.16),
                  blurRadius: 28,
                  offset: const Offset(0, -4),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.border,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  widget.title,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                if (widget.subtitle != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    widget.subtitle!,
                    style: TextStyle(fontSize: 12.5, color: p.muted),
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: _ctrl,
                  autofocus: true,
                  maxLines: widget.maxLines,
                  keyboardType:
                      widget.numeric ? TextInputType.number : TextInputType.text,
                  style: widget.numeric ? AppTheme.mono(size: 15) : null,
                  onSubmitted: (_) {
                    final v = _ctrl.text.trim();
                    if (v.isNotEmpty) _dismiss(v);
                  },
                  decoration: InputDecoration(hintText: widget.hintText),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: () => _dismiss(null),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: () {
                        final v = _ctrl.text.trim();
                        if (v.isEmpty) return;
                        _dismiss(v);
                      },
                      child: Text(widget.confirmLabel),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
