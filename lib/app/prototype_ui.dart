import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'prototype_widgets.dart';

String semanticsIdPart(String value) =>
    value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');

Widget _semanticTarget(String? identifier, Widget child) {
  final value = identifier?.trim();
  if (value == null || value.isEmpty) return child;
  return Semantics(identifier: value, container: true, child: child);
}

class PrototypeHeader extends StatelessWidget {
  const PrototypeHeader({
    required this.title,
    required this.wide,
    this.actions = const [],
    this.padTitle = false,
    super.key,
  });
  final String title;
  final bool wide;
  final List<Widget> actions;
  final bool padTitle;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Padding(
      padding: wide
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 1)
          : const EdgeInsets.fromLTRB(9, 4, 9, 7),
      child: Row(
        children: [
          if (!padTitle) ...[
            PrototypeIconButton(
              icon: 'back',
              semanticIdentifier: 'navigate-back',
              semanticLabel: MaterialLocalizations.of(context)
                  .backButtonTooltip,
              onPressed: () => Navigator.maybePop(context),
            ),
            const SizedBox(width: 1),
          ],
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(left: padTitle ? 10 : 0),
              child: Text(
                title,
                style: AppTypography.style(
                  fontSize: 18,
                  fontWeight: 550,
                  color: palette.foreground,
                ),
              ),
            ),
          ),
          for (final action in actions) ...[const SizedBox(width: 1), action],
        ],
      ),
    );
  }
}

class PrototypeIconButton extends StatelessWidget {
  const PrototypeIconButton({
    required this.icon,
    required this.onPressed,
    required this.semanticLabel,
    this.semanticIdentifier,
    this.width = 44,
    super.key,
  });
  final String icon;
  final VoidCallback onPressed;
  final String semanticLabel;
  final String? semanticIdentifier;
  final double width;

  @override
  Widget build(BuildContext context) => _semanticTarget(
    semanticIdentifier,
    SizedBox(
      width: width,
      height: 44,
      child: IconButton(
        tooltip: semanticLabel,
        padding: EdgeInsets.zero,
        constraints: BoxConstraints.tightFor(width: width, height: 44),
        style: IconButton.styleFrom(
          foregroundColor: context.prototype.foreground,
          minimumSize: Size(width, 44),
          maximumSize: Size(width, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onPressed,
        icon: PrototypeIcon(
          icon,
          color: context.prototype.foreground,
          size: MediaQuery.orientationOf(context) == Orientation.landscape
              ? 20
              : 23,
        ),
      ),
    ),
  );
}

enum PrototypeButtonKind {
  primary,
  secondary,
  link,
  dangerLink,
  secondaryDanger,
}

class PrototypeButton extends StatelessWidget {
  const PrototypeButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.kind = PrototypeButtonKind.primary,
    this.semanticIdentifier,
    super.key,
  });
  final String label;
  final VoidCallback? onPressed;
  final String? icon;
  final PrototypeButtonKind kind;
  final String? semanticIdentifier;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final link =
        kind == PrototypeButtonKind.link ||
        kind == PrototypeButtonKind.dangerLink;
    final foreground = switch (kind) {
      PrototypeButtonKind.primary => palette.onPrimaryButton,
      PrototypeButtonKind.link ||
      PrototypeButtonKind.secondary => palette.accent,
      _ => palette.danger,
    };
    return _semanticTarget(
      semanticIdentifier,
      SizedBox(
        width: double.infinity,
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: foreground,
            backgroundColor: link
                ? Colors.transparent
                : kind == PrototypeButtonKind.primary
                ? palette.primaryButton
                : palette.subtle,
            minimumSize: const Size(44, 46),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            textStyle: AppTypography.style(
              fontSize: link ? 14 : 15,
              fontWeight: 550,
              color: foreground,
              letterSpacing: 0,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                PrototypeIcon(icon!, color: foreground),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(label, textAlign: TextAlign.center)),
            ],
          ),
        ),
      ),
    );
  }
}

class PrototypeRow extends StatelessWidget {
  const PrototypeRow({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
    this.bottomBorder = true,
    this.semanticIdentifier,
    super.key,
  });
  final String title;
  final String subtitle;
  final String icon;
  final VoidCallback onTap;
  final bool bottomBorder;
  final String? semanticIdentifier;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return _semanticTarget(
      semanticIdentifier,
      Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 61),
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              border: bottomBorder
                  ? Border(bottom: BorderSide(color: palette.line))
                  : null,
            ),
            child: Row(
              children: [
                PrototypeIcon(icon, color: palette.accent),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: AppTypography.style(
                          fontSize: 15,
                          fontWeight: 550,
                          color: palette.foreground,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: AppTypography.style(
                          fontSize: 12,
                          height: 1.55,
                          fontWeight: 400,
                          color: palette.dim,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 11),
                RotatedBox(
                  quarterTurns: 2,
                  child: PrototypeIcon(
                    'back',
                    width: 17,
                    height: 23,
                    color: palette.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PrototypeInfoRow extends StatelessWidget {
  const PrototypeInfoRow({
    required this.label,
    required this.value,
    this.last = false,
    super.key,
  });
  final String label;
  final String value;
  final bool last;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 11),
    decoration: BoxDecoration(
      border: last
          ? null
          : Border(bottom: BorderSide(color: context.prototype.line)),
    ),
    child: Row(
      children: [
        Text(label, style: TextStyle(color: context.prototype.dim)),
        const SizedBox(width: 12),
        Expanded(child: Text(value, textAlign: TextAlign.end)),
      ],
    ),
  );
}

Future<T?> showPrototypeModal<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final wide =
      MediaQuery.sizeOf(context).width >= 520 &&
      MediaQuery.sizeOf(context).width > MediaQuery.sizeOf(context).height;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: const Color(0x55000000),
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 230),
    pageBuilder: (sheetContext, _, _) {
      final size = MediaQuery.sizeOf(sheetContext);
      return Padding(
        padding: MediaQuery.viewInsetsOf(sheetContext),
        child: Align(
          alignment: wide ? Alignment.centerRight : Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: wide ? 350 : 560,
              minHeight: wide ? size.height : 0,
              maxHeight: size.height * (wide ? 1 : 0.9),
            ),
            child: Material(
              color: sheetContext.prototype.dark
                  ? const Color(0xff191b1f)
                  : Colors.white,
              clipBehavior: Clip.antiAlias,
              borderRadius: wide
                  ? const BorderRadius.horizontal(left: Radius.circular(16))
                  : const BorderRadius.vertical(top: Radius.circular(22)),
              child: SafeArea(
                top: wide,
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(22, wide ? 4 : 12, 22, 26),
                  child: builder(sheetContext),
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (context, animation, _, child) {
      if (reduceMotion) return child;
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOut);
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: wide ? const Offset(1, 0) : const Offset(0, 1),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class PrototypeSheetTitle extends StatelessWidget {
  const PrototypeSheetTitle(this.title, {required this.onClose, super.key});
  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: AppTypography.style(
              fontSize: 17,
              fontWeight: 550,
              color: context.prototype.foreground,
            ),
          ),
        ),
        PrototypeIconButton(
          icon: 'close',
          semanticIdentifier: 'close-sheet',
          onPressed: onClose,
          semanticLabel: '关闭',
        ),
      ],
    ),
  );
}
