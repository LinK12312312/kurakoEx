import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Compact hint banner that can be permanently dismissed by tapping its × button.
class DismissibleHintBanner extends StatefulWidget {
  const DismissibleHintBanner({
    super.key,
    required this.prefKey,
    required this.text,
  });

  final String prefKey;
  final String text;

  @override
  State<DismissibleHintBanner> createState() => _DismissibleHintBannerState();
}

class _DismissibleHintBannerState extends State<DismissibleHintBanner> {
  static const _prefix = 'dismissed_hint_';
  static final Set<String> _dismissedCache = <String>{};
  static final Set<String> _loadedKeys = <String>{};

  bool _visible = false;

  String get _fullKey => '$_prefix${widget.prefKey}';

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void didUpdateWidget(DismissibleHintBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.prefKey != widget.prefKey) {
      _init();
    }
  }

  void _init() {
    final key = _fullKey;
    if (_dismissedCache.contains(key)) {
      _visible = false;
      return;
    }
    if (_loadedKeys.contains(key)) {
      _visible = true;
      return;
    }
    _visible = false;
    SharedPreferences.getInstance().then((prefs) {
      final dismissed = prefs.getBool(key) ?? false;
      _loadedKeys.add(key);
      if (dismissed) _dismissedCache.add(key);
      if (mounted && _fullKey == key) {
        setState(() => _visible = !dismissed);
      }
    }).catchError((_) {});
  }

  void _dismiss() {
    final key = _fullKey;
    _dismissedCache.add(key);
    _loadedKeys.add(key);
    setState(() => _visible = false);
    SharedPreferences.getInstance().then((prefs) {
      return prefs.setBool(key, true);
    }).catchError((_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedOpacity(
        opacity: _visible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        child: !_visible
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.55,
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 14,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            widget.text,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '不再提示',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 28,
                            minHeight: 28,
                          ),
                          padding: EdgeInsets.zero,
                          icon: Icon(
                            Icons.close,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          onPressed: _dismiss,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
