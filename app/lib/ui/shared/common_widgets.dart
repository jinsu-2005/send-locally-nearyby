import 'package:flutter/material.dart';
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

class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor ?? p.border),
      ),
      padding: padding,
      child: child,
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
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
    final dirIcon = transfer.direction == 'incoming'
        ? LucideIcons.arrowDownLeft
        : LucideIcons.arrowUpRight;

    return SurfaceCard(
      borderColor: p.cyan.withValues(alpha: 0.4),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(dirIcon, size: 17, color: p.cyan),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  transfer.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                isPaused ? 'Paused' : formatSpeed(transfer.speedBytesPerSec),
                style: AppTheme.mono(size: 12.5, weight: FontWeight.w600, color: p.cyan),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: transfer.progress,
              minHeight: 5,
              backgroundColor: p.surfaceAlt,
              valueColor: AlwaysStoppedAnimation<Color>(isPaused ? p.amber : p.cyan),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${formatBytes(transfer.bytesTransferred)} / ${formatBytes(transfer.totalBytes)}'
                  '${eta.isNotEmpty ? ' · $eta' : ''}'
                  ' · ${transfer.peerAlias}',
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
