import 'package:flutter/material.dart';
import '../models/remote_models.dart';

/// Dual-column dark purple-gold Live Quota Card (GEMINI | OTHER × 5h / Weekly).
class LiveQuotaCard extends StatelessWidget {
  final LiveQuotaInfo? quota;
  final bool refreshing;
  final VoidCallback? onRefresh;
  final DateTime? now;
  final bool useLocalTime;

  const LiveQuotaCard({
    super.key,
    required this.quota,
    this.refreshing = false,
    this.onRefresh,
    this.now,
    this.useLocalTime = true,
  });

  static Color progressColorFor(int percent) {
    if (percent >= 50) return const Color(0xFF4ADE80); // Emerald green
    if (percent >= 20) return const Color(0xFFFBBF24); // Amber yellow
    return const Color(0xFFFB7185); // Rose red
  }

  @override
  Widget build(BuildContext context) {
    final q = quota;
    final available = q != null && q.available;
    final updatedRel = q?.fetchedAt != null
        ? formatRelativeTime(q!.fetchedAt, now: now)
        : '';

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF231836),
            Color(0xFF191128),
          ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: available
              ? const Color(0xFF6B4E9B).withValues(alpha: 0.75)
              : const Color(0xFF34254D),
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF8B5CF6).withValues(alpha: 0.12),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.auto_awesome_rounded,
                  size: 16,
                  color: Color(0xFFFBBF24),
                ),
                const SizedBox(width: 6),
                const Text(
                  'LIVE QUOTA',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.0,
                    color: Color(0xFFFDE68A),
                  ),
                ),
                const Spacer(),
                Text(
                  available
                      ? (updatedRel.isNotEmpty ? 'Updated $updatedRel' : 'Live')
                      : 'Unavailable',
                  style: TextStyle(
                    fontSize: 11,
                    color: available
                        ? Colors.white.withValues(alpha: 0.6)
                        : Colors.amber.withValues(alpha: 0.8),
                  ),
                ),
                if (onRefresh != null) ...[
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 26,
                    height: 26,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      tooltip: 'Refresh quota',
                      onPressed: refreshing ? null : onRefresh,
                      icon: refreshing
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              Icons.refresh_rounded,
                              size: 16,
                              color: Colors.white.withValues(alpha: 0.75),
                            ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            if (!available)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF34254D)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 15,
                      color: Colors.white.withValues(alpha: 0.6),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        (q?.reason != null && q!.reason!.isNotEmpty)
                            ? 'Quota unavailable (${q.reason})'
                            : 'Quota unavailable on this host. Pull down to retry.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.white.withValues(alpha: 0.68),
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildColumn(
                        label: q.gemini?.label ?? 'GEMINI',
                        badgeColor: const Color(0xFF4FACFE),
                        group: q.gemini,
                      ),
                    ),
                    Container(
                      width: 1,
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      color: const Color(0xFF3A2959),
                    ),
                    Expanded(
                      child: _buildColumn(
                        label: q.other?.label ?? 'OTHER',
                        badgeColor: const Color(0xFFFBBF24),
                        group: q.other,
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

  Widget _buildColumn({
    required String label,
    required Color badgeColor,
    required QuotaGroup? group,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: badgeColor.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: badgeColor.withValues(alpha: 0.45)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.7,
              color: badgeColor,
            ),
          ),
        ),
        const SizedBox(height: 8),
        _buildWindowMetric('5h', group?.fiveHour),
        const SizedBox(height: 9),
        _buildWindowMetric('Weekly', group?.weekly),
      ],
    );
  }

  Widget _buildWindowMetric(String windowLabel, QuotaWindow? window) {
    if (window == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                windowLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.white.withValues(alpha: 0.7),
                ),
              ),
              Text(
                '—',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white.withValues(alpha: 0.45),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: 0,
              minHeight: 5,
              backgroundColor: const Color(0xFF2D2044),
              valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF475569)),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'Unavailable',
            style: TextStyle(
              fontSize: 10,
              color: Colors.white.withValues(alpha: 0.45),
            ),
          ),
        ],
      );
    }

    final barColor = progressColorFor(window.remainingPercent);
    final resetText = formatQuotaReset(
      window.resetTime,
      now: now,
      useLocalTime: useLocalTime,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              windowLabel,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: Colors.white.withValues(alpha: 0.78),
              ),
            ),
            Text(
              '${window.remainingPercent}%',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: barColor,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: window.remainingFraction,
            minHeight: 5.5,
            backgroundColor: const Color(0xFF2D2044),
            valueColor: AlwaysStoppedAnimation<Color>(barColor),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          resetText,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10,
            color: Colors.white.withValues(alpha: 0.56),
          ),
        ),
      ],
    );
  }
}
