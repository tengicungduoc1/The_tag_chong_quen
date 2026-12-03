import 'package:flutter/material.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    super.key,
    this.onGoogle,
    this.onRetry,
    this.progress,
    this.message,
  });

  final VoidCallback? onGoogle, onRetry;
  final String? progress, message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), cs = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return Align(
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: CircleAvatar(
                  radius: 24,
                  backgroundColor: cs.primaryContainer,
                  foregroundColor: cs.onPrimaryContainer,
                  child: const Icon(Icons.person_outline),
                ),
              ),
              const SizedBox(height: 16),
              Semantics(
                header: true,
                child: Text(
                  'Tài khoản',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Dùng một tài khoản Google để quản lý cùng nhóm và thẻ trên Android và web.',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 24),
              if (progress case final label?)
                Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 20,
                        height: 20,
                        child: MediaQuery.disableAnimationsOf(context)
                            ? const Icon(Icons.hourglass_top, size: 20)
                            : const CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text(label)),
                    ],
                  ),
                )
              else if (onGoogle != null) ...[
                OutlinedButton.icon(
                  onPressed: onGoogle,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    backgroundColor: dark
                        ? const Color(0xff131314)
                        : Colors.white,
                    foregroundColor: dark
                        ? const Color(0xffe3e3e3)
                        : const Color(0xff1f1f1f),
                    side: BorderSide(
                      color: dark
                          ? const Color(0xff8e918f)
                          : const Color(0xff747775),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                  ),
                  icon: ExcludeSemantics(
                    child: Image.asset(
                      'assets/google-g.png',
                      width: 18,
                      height: 18,
                      fit: BoxFit.contain,
                    ),
                  ),
                  label: const Text(
                    'Đăng nhập bằng Google',
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Lần đầu dùng nút này cũng là đăng ký. Không cần tạo mật khẩu riêng.',
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
                if (onRetry != null)
                  TextButton(
                    onPressed: onRetry,
                    child: const Text('Thử lại phiên đã lưu'),
                  ),
              ] else
                Material(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                  child: const ListTile(
                    leading: Icon(Icons.info_outline),
                    title: Text('Chưa thiết lập đăng nhập'),
                    subtitle: Text('Bản này chưa kết nối dịch vụ tài khoản.'),
                  ),
                ),
              if (message case final error? when progress == null) ...[
                const SizedBox(height: 16),
                Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: cs.error)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
