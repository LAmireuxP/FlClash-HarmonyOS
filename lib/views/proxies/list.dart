import 'dart:math';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/appearance/appearance.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'card.dart';
import 'common.dart';
import 'group_surface.dart';
import 'unfold.dart';

part 'list_header.dart';

const _headerInset = 10.0;
const _headerButtonInset = 4.0;
const _liftDistance = 16.0;
const _lastRowGrowth = _headerInset - proxyGridSpacing;

class ProxiesListView extends ConsumerWidget {
  const ProxiesListView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final groups = ref.watch(
      proxiesListStateProvider.select((state) => state.groups),
    );
    final isSearching = ref.watch(
      queryProvider(
        QueryTag.proxies,
      ).select((query) => SearchQuery(query).isNotEmpty),
    );
    return NullStatusSwitcher(
      isEmpty: groups.isEmpty,
      isSearching: isSearching,
      nullStatus: NullStatus(
        illustration: NullStatusIllustration.proxies,
        label: appLocalizations.nullTip(appLocalizations.proxies),
      ),
      child: _GroupList(groups),
    );
  }
}

class _GroupList extends ConsumerStatefulWidget {
  final List<Group> groups;

  const _GroupList(this.groups);

  @override
  ConsumerState<_GroupList> createState() => _GroupListState();
}

class _GroupListState extends ConsumerState<_GroupList> {
  late final ScrollController _controller;
  int _columns = 1;
  int _groupColumns = 1;
  double _gap = 0;

  @override
  void initState() {
    super.initState();
    _controller = sheetScrollController(context);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleChange(String groupName) {
    _autoScrollToGroup(groupName);
    final unfolded = Set.of(ref.read(unfoldSetProvider))
      ..addOrRemove(groupName);
    ref.read(proxiesActionProvider.notifier).updateCurrentUnfoldSet(unfolded);
  }

  double _getGroupOffset(String groupName) {
    if (!_controller.hasClients || _controller.position.maxScrollExtent == 0) {
      return 0;
    }
    final state = ref.read(proxiesListStateProvider);
    final rowExtent = getRowExtent(state.proxyCardType);
    final headerExtent = listHeaderHeight + _gap;
    return groupOffset(
      groups: widget.groups,
      groupName: groupName,
      groupColumns: _groupColumns,
      extentOf: (group) {
        if (!state.currentUnfoldSet.contains(group.name)) {
          return headerExtent;
        }
        final rowCount = (group.all.length + _columns - 1) ~/ _columns;
        return headerExtent + _rowsExtent(rowCount, rowExtent);
      },
    );
  }

  void _autoScrollToGroup(String groupName) {
    if (!_controller.hasClients) {
      return;
    }
    final pixels = _controller.position.pixels;
    final offset = _getGroupOffset(groupName);
    scrollToMakeVisible(
      _controller,
      containerHeight: max(
        _controller.position.viewportDimension - context.contentTopPadding,
        0,
      ),
      pixels: pixels,
      start: offset,
      end: offset + listHeaderHeight,
    );
  }

  void _scrollToGroupSelected(Group group) {
    final rowOffset = selectedRowOffset(
      proxies: group.all,
      selectedProxyName: ref.read(selectedProxyNameProvider(group.name)),
      columns: _columns,
      rowExtent: getRowExtent(ref.read(proxiesListStateProvider).proxyCardType),
    );
    if (rowOffset == null) {
      return;
    }
    animateScrollTo(_controller, _getGroupOffset(group.name) + rowOffset);
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups;
    final cardType = ref.watch(
      proxiesListStateProvider.select((state) => state.proxyCardType),
    );
    ref.watch(themeSettingProvider.select((state) => state.textScale));
    final viewMode = ref.watch(viewModeProvider);
    final proxiesLayout = ref.watch(
      proxiesStyleSettingProvider.select((state) => state.layout),
    );
    return WidthBuilder(
      builder: (_, maxWidth) {
        final gap = cardSpacingOf(context, viewMode);
        final margin = context.listInsets.margin;
        final width = max(maxWidth - margin * 2, 0.0);
        final groupColumns = getGroupColumns(viewMode, width, gap);
        final groupWidth = (width - gap * (groupColumns - 1)) / groupColumns;
        final columns = getProxiesColumns(
          max(groupWidth - _headerInset * 2, 0),
          proxiesLayout,
        );
        _columns = columns;
        _groupColumns = groupColumns;
        _gap = gap;
        Widget buildGroup(Group group) => _GroupSliver(
          key: _GroupSliverKey(group.name),
          group: group,
          columns: columns,
          cardType: cardType,
          gap: gap,
          onChange: _handleChange,
          onScrollToSelected: _scrollToGroupSelected,
        );
        Widget buildList({required List<Widget> slivers}) =>
            ArrivalCacheExtentBuilder(
              builder: (cacheExtent) => CustomScrollView(
                key: proxiesListStoreKey,
                controller: _controller,
                scrollCacheExtent: cacheExtent,
                slivers: slivers,
              ),
            );
        return Scrollbar(
          controller: _controller,
          thumbVisibility: true,
          child: buildList(
            slivers: [
              PinnedHeaderSliver(
                child: SizedBox(height: context.contentTopPadding),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: margin),
                sliver: groupColumns == 1
                    ? SliverMainAxisGroup(
                        slivers: groups.map(buildGroup).toList(),
                      )
                    : SliverCrossAxisGroup(
                        slivers: [
                          for (
                            var column = 0;
                            column < groupColumns;
                            column++
                          ) ...[
                            if (column > 0)
                              SliverConstrainedCrossAxis(
                                maxExtent: gap,
                                sliver: const SliverToBoxAdapter(),
                              ),
                            SliverCrossAxisExpanded(
                              flex: 1,
                              sliver: SliverMainAxisGroup(
                                slivers: [
                                  for (
                                    var index = column;
                                    index < groups.length;
                                    index += groupColumns
                                  )
                                    buildGroup(groups[index]),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(height: 16 + context.bottomInset),
              ),
            ],
          ),
        );
      },
    );
  }
}

double _rowsExtent(int rowCount, double rowExtent) =>
    rowCount == 0 ? 0 : rowCount * rowExtent + _lastRowGrowth;

class _GroupSliverKey extends ValueKey<String> {
  const _GroupSliverKey(super.value);
}

/// Watches only its own group's fold state, so folding one group leaves the
/// cards of every other group untouched, and keeps its rows sliver while the
/// inputs that shape it are equal.
class _GroupSliver extends ConsumerStatefulWidget {
  const _GroupSliver({
    super.key,
    required this.group,
    required this.columns,
    required this.cardType,
    required this.gap,
    required this.onChange,
    required this.onScrollToSelected,
  });

  final Group group;
  final int columns;
  final ProxyCardType cardType;
  final double gap;
  final void Function(String groupName) onChange;
  final ValueChanged<Group> onScrollToSelected;

  @override
  ConsumerState<_GroupSliver> createState() => _GroupSliverState();
}

class _GroupSliverState extends ConsumerState<_GroupSliver>
    with SingleTickerProviderStateMixin {
  Widget? _rows;
  (double, double)? _rowsShape;
  double _rowExtent = 0;
  late final _controller = AnimationController(
    vsync: this,
    value: ref.read(unfoldSetProvider).contains(widget.group.name) ? 1 : 0,
  );

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((_) => setState(() {}));
    ref.listenManual(
      unfoldSetProvider.select((state) => state.contains(widget.group.name)),
      (_, isExpand) => _handleUnfold(isExpand),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleUnfold(bool isExpand) {
    UnfoldMotion.run(
      _controller,
      open: isExpand,
      animate: !context.disableAnimations,
    );
  }

  @override
  void didUpdateWidget(_GroupSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.group != oldWidget.group ||
        widget.columns != oldWidget.columns ||
        widget.cardType != oldWidget.cardType) {
      _rows = null;
    }
  }

  Widget _buildCard(Proxy proxy) {
    final group = widget.group;
    final cardType = widget.cardType;
    return MemoBuilder(
      inputs: [proxy, group.name, group.type, group.testUrl, cardType],
      builder: (context) => SurfaceScope(
        level: context.raisedSurfaceLevel,
        child: Padding(
          padding: const EdgeInsets.only(bottom: proxyGridSpacing),
          child: ProxyCard(
            key: ValueKey('${group.name}.${proxy.name}'),
            testUrl: group.testUrl,
            type: cardType,
            groupType: group.type,
            proxy: proxy,
            groupName: group.name,
          ),
        ),
      ),
    );
  }

  /// Rows past the [count] the unfolding shows stay hidden until it settles,
  /// and build one after another behind the ones it shows.
  Widget _buildRows(double extent, double unfoldingExtent, int count) {
    final proxies = widget.group.all;
    final columns = widget.columns;
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: _headerInset),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 8,
          mainAxisExtent: extent,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final row = index ~/ columns;
            final proxy = proxies[index];
            return UnfoldRow(
              key: ValueKey(proxy.name),
              motion: _controller,
              buildAfter: row < count
                  ? max(0.0, 1 - (row + 1) * extent / unfoldingExtent)
                  : min(0.6 + 0.1 * (row - count), 0.95),
              builder: (_) => _buildCard(proxy),
            );
          },
          childCount: proxies.length,
          addAutomaticKeepAlives: false,
          findChildIndexCallback: proxyIndexFinder(proxies),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groupName = widget.group.name;
    final isExpand = ref.watch(
      unfoldSetProvider.select((state) => state.contains(groupName)),
    );
    final unfolded = _controller.isCompleted;
    Widget? rows;
    if (!_controller.isDismissed && widget.group.all.isNotEmpty) {
      final extent = getRowExtent(widget.cardType);
      final columns = widget.columns;
      final rowCount = (widget.group.all.length + columns - 1) ~/ columns;
      final visible = min(
        rowCount.toDouble(),
        MediaQuery.sizeOf(context).height / extent,
      );
      final count = min(rowCount, visible.floor() + 1);
      final unfoldingExtent =
          count * extent + (count == rowCount ? _lastRowGrowth : 0);
      if (_rows == null || _rowsShape != (extent, unfoldingExtent)) {
        _rows = _buildRows(extent, unfoldingExtent, count);
        _rowsShape = (extent, unfoldingExtent);
      }
      if (unfolded) {
        _rowExtent = extent;
      }
      rows = UnfoldSliver(
        motion: _controller,
        unfoldingExtent: unfoldingExtent,
        reach: context.isLiquid ? 0 : AppCorner.xl.ap(context),
        clipOverlap: context.isLiquid ? listHeaderHeight / 2 : 0,
        decoration: proxyGroupDecoration(context),
        sliver: SliverMainAxisGroup(
          slivers: [
            _rows!,
            const SliverToBoxAdapter(child: SizedBox(height: _lastRowGrowth)),
          ],
        ),
      );
    } else {
      _rows = null;
    }
    Widget buildHeader({double floating = 0, double lift = 0}) => SizedBox(
      height: listHeaderHeight,
      child: ListHeader(
        enterAnimated: false,
        floating: floating,
        lift: lift,
        onScrollToSelected: widget.onScrollToSelected,
        key: ValueKey(groupName),
        isExpand: isExpand,
        unfolded: unfolded,
        unfold: _controller,
        group: widget.group,
        onChange: widget.onChange,
      ),
    );
    return _buildGroup(isExpand, buildHeader, rows);
  }

  /// The cover keeps scrolled rows from showing around the pinned top corners.
  Widget _buildGroup(
    bool isExpand,
    Widget Function({double floating, double lift}) buildHeader,
    Widget? rows,
  ) {
    double fraction(double distance) =>
        (distance / _liftDistance).clamp(0.0, 1.0);
    Widget withHeader(Widget child) => SliverPadding(
      padding: EdgeInsets.only(bottom: widget.gap),
      sliver: SliverMainAxisGroup(
        slivers: [
          PinnedHeaderSliver(child: child),
          ?rows,
        ],
      ),
    );
    final columns = widget.columns;
    final rowCount = (widget.group.all.length + columns - 1) ~/ columns;
    final rowsExtent = isExpand ? _rowsExtent(rowCount, _rowExtent) : 0.0;
    final coversRows = !_controller.isDismissed;
    final groupExtent =
        listHeaderHeight +
        (coversRows ? _rowsExtent(rowCount, getRowExtent(widget.cardType)) : 0);
    (double, double, double, Color, bool)? headerState;
    Widget? group;
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final beyondCache =
            constraints.remainingCacheExtent <= 0 ||
            constraints.scrollOffset + constraints.cacheOrigin >= groupExtent;
        final under = isExpand
            ? constraints.scrollOffset + constraints.overlap
            : 0.0;
        final state = beyondCache
            ? null
            : (
                fraction(under),
                fraction(min(under, rowsExtent - under)),
                isExpand ? constraints.overlap : 0.0,
                context.surfaceLevel.colorOf(context.colorScheme),
                context.isLiquid,
              );
        if (group != null && state == headerState) {
          return group!;
        }
        headerState = state;
        if (state == null) {
          return group = coversRows
              ? withHeader(SizedBox(height: listHeaderHeight))
              : SliverPadding(
                  padding: EdgeInsets.only(bottom: groupExtent + widget.gap),
                );
        }
        final (floating, lift, cover, pageColor, _) = state;
        return group = withHeader(
          RepaintBoundary(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                ...proxyStickyDecals(
                  context,
                  cover: cover,
                  pageColor: pageColor,
                  coversRows: coversRows,
                  floating: floating,
                ),
                buildHeader(floating: floating, lift: lift),
              ],
            ),
          ),
        );
      },
    );
  }
}

class ListHeader extends ConsumerWidget {
  final Group group;

  final Function(String groupName) onChange;
  final ValueChanged<Group> onScrollToSelected;
  final bool isExpand;

  /// Whether the rows have settled under the header, squaring its bottom.
  final bool unfolded;

  final bool enterAnimated;

  /// How far the group's own rows have scrolled under the pinned header, as a
  /// fraction of the distance that rounds its bottom corners.
  final double floating;

  /// The shadow that lifts the header off the rows under it.
  final double lift;

  final Animation<double> unfold;

  const ListHeader({
    super.key,
    this.enterAnimated = true,
    this.floating = 0,
    this.lift = 0,
    required this.group,
    required this.onChange,
    required this.onScrollToSelected,
    required this.isExpand,
    required this.unfolded,
    required this.unfold,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groupName = group.name;
    final isDelayTesting = ref.watch(
      delayTestingGroupsProvider.select((state) => state.contains(groupName)),
    );
    final colorScheme = context.colorScheme;
    final level = floating > 0
        ? SurfaceLevel.floatingOf(colorScheme)
        : context.raisedSurfaceLevel;
    final radius = AppCorner.xl.ap(context);
    final shape = AppShape.vertical(
      top: radius,
      bottom: unfolded ? radius * floating : radius,
    );
    final shadows = lift == 0 ? null : _floatingShadows(colorScheme, lift);
    final liquid = context.isLiquid;
    final card = Card(
      enterActionsOnRight: true,
      enterAnimated: enterAnimated,
      radius: radius - _headerButtonInset,
      fill: const Color(0x00000000),
      child: Padding(
        padding: const EdgeInsets.all(_headerInset - _headerButtonInset),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Row(
                children: [
                  _GroupIcon(src: group.icon, name: groupName),
                  Flexible(child: _GroupSummary(groupName: groupName)),
                ],
              ),
            ),
            _GroupActions(
              isExpand: isExpand,
              unfold: unfold,
              isDelayTesting: isDelayTesting,
              groupType: group.type.name,
              onScrollToSelected: () => onScrollToSelected(group),
              onDelayTest: () {
                ref
                    .read(proxiesActionProvider.notifier)
                    .delayTestPageGroup(groupName);
              },
              onToggle: () {
                onChange(groupName);
              },
            ),
          ],
        ),
      ),
      onPressed: () {
        onChange(groupName);
      },
    );
    final inner = Padding(
      padding: const EdgeInsets.all(_headerButtonInset),
      child: SurfaceScope(
        // Card fills one level above its scope.
        level: SurfaceLevel.values[level.index - 1],
        child: card,
      ),
    );
    if (!liquid) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: level.colorOf(colorScheme),
          shape: shape,
          shadows: shadows,
        ),
        child: inner,
      );
    }
    return proxyLiquidHeader(
      context,
      shape: shape,
      radius: radius,
      unfolded: unfolded,
      floating: floating,
      unfold: unfold,
      shadows: shadows,
      child: inner,
    );
  }
}

List<BoxShadow> _floatingShadows(ColorScheme colorScheme, double lift) {
  final strength = colorScheme.brightness == Brightness.dark ? 3.0 : 1.0;
  return [
    BoxShadow(
      color: colorScheme.shadow.withValues(alpha: 0.08 * strength * lift),
      blurRadius: 16,
      offset: const Offset(0, 4),
    ),
    BoxShadow(
      color: colorScheme.shadow.withValues(alpha: 0.04 * strength * lift),
      blurRadius: 3,
      offset: const Offset(0, 1),
    ),
  ];
}
