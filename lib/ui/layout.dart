import 'package:flutter/widgets.dart';

/// Tablets (shortest side 600 dp or more) get their own layouts. Phones keep
/// theirs unchanged, in landscape too.
bool isTablet(BuildContext context) => MediaQuery.sizeOf(context).shortestSide >= 600;

/// A tablet held sideways: room for two panes side by side.
bool isTabletLandscape(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.shortestSide >= 600 && size.width > size.height;
}

/// Content wider than this reads poorly on a tablet; it is centred instead.
const tabletMaxContentWidth = 760.0;

/// Centres [child] at most [maxWidth] wide.
class MaxWidth extends StatelessWidget {
  const MaxWidth({super.key, required this.child, this.maxWidth = tabletMaxContentWidth});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child),
      );
}
