import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_catalog.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../theme/motion.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
    this.entryFocus,
  });
  final LocalStore store;
  final SourceSite source;
  final String query;

  /// 电视端由外壳管理的焦点入口：光标切到搜索标签时停留在标签上，
  /// 按下方向键后才通过该节点进入搜索页内容（键盘模式为键盘首键，否则为搜索框）。
  final FocusNode? entryFocus;

  @override
  State<SearchPage> createState() => SearchPageState();
}

class SearchPageState extends State<SearchPage> {
  late final _controller = TextEditingController(text: widget.query);
  final _focus = FocusNode();
  late final _translationListenable = Listenable.merge([
    contentTranslation.active,
    contentTranslation.revision,
  ]);
  late final List<CatalogCategory> _categories =
      widget.source.searchCategories.isEmpty
      ? const []
      : [CatalogCategory.all, ...widget.source.searchCategories];
  late AppRepository _repository;
  late SourceCatalog _catalog;
  DramaFeed? _results;
  String _submitted = '';
  String _category = CatalogCategory.all.id;
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _suggestion = 0;
  final _shownSuggestions = <Object>{};
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    _catalog = SourceCatalog(_repository, widget.source);
    if (widget.query.trim().isNotEmpty) _submit(widget.query);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _suggestion++;
    unawaited(_repository.cancelSuggestions());
    _results?.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 切换到搜索标签时清空上一次的查询与结果（电视键盘模式下使用）。
  void reset() {
    _debounce?.cancel();
    _suggestion++;
    _controller.clear();
    _results?.dispose();
    _shownSuggestions.clear();
    if (!mounted) return;
    setState(() {
      _results = null;
      _submitted = '';
      _suggestions = const [];
      _category = CatalogCategory.all.id;
    });
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  void _loadResults(String query, String category) {
    _results?.dispose();
    final results = _results = DramaFeed(
      load: (page, _) => _catalog.search(query, page: page, category: category),
    )..addListener(() => setState(() {}));
    unawaited(results.reload());
  }

  void _submit(String text) {
    final query = text.trim();
    if (query.isEmpty) return;
    _controller.text = query;
    _focus.unfocus();
    _debounce?.cancel();
    _suggestion++;
    unawaited(
      widget.store
          .rememberSearch(query, source: widget.source.id)
          .catchError((Object _) {}),
    );
    _loadResults(query, _category);
    setState(() {
      _submitted = query;
      _suggestions = const [];
    });
  }

  void _selectCategory(String id) {
    if (id == _category) return;
    _category = id;
    if (_submitted.isNotEmpty) {
      _loadResults(_submitted, id);
    }
    setState(() {});
  }

  String _categoryName(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id ? tr(tab.name) : tab.name;

  String _categoryLabel(CatalogCategory tab) {
    final name = _categoryName(tab);
    final english = contentTranslation.active.value
        ? contentTranslation.lookup(name)
        : null;
    return english == null ? name : '$name · $english';
  }

  Future<void> _pickCategory(BuildContext anchor) async {
    final value = await showChoicePanel<String>(
      context: anchor,
      title: tr('全部分类'),
      options: [
        for (final tab in _categories)
          ChoiceOption(
            tab.id,
            _categoryName(tab),
            translate: contentTranslation.active.value
                ? _categoryName(tab)
                : null,
          ),
      ],
      selected: _category,
      grid: ChoiceGrid.categories,
    );
    if (value != null) _selectCategory(value);
  }

  Widget? _categoryTabs(BuildContext context) {
    if (_categories.isEmpty) return null;
    final form = AppScope.formFactorOf(context);
    final inset = switch (form) {
      FormFactor.phone => 0.0,
      FormFactor.pad || FormFactor.window => 24.0,
      FormFactor.television => televisionInset,
    };
    return ListenableBuilder(
      listenable: _translationListenable,
      builder: (context, _) => Padding(
        padding: EdgeInsets.symmetric(horizontal: inset),
        child: CategoryTabs<String>(
          options: [
            for (final tab in _categories)
              ChoiceOption(tab.id, _categoryLabel(tab)),
          ],
          selected: _category,
          onSelected: _selectCategory,
          onShowAll: _pickCategory,
        ),
      ),
    );
  }

  void _changed(String text) {
    _debounce?.cancel();
    final query = text.trim();
    final generation = ++_suggestion;
    if (!widget.source.searchSuggestions || query.isEmpty) {
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await _repository.suggestions(widget.source.id, query);
        if (mounted && generation == _suggestion) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) => openDramaDetail(context, widget.store, drama);

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    // 电视键盘模式下进入搜索页直接显示专用字母键盘界面，无需再唤出输入法。
    if (television && widget.store.televisionKeyboard) {
      return _televisionKeyboard(context);
    }
    // 外壳托管入口焦点时不再 autofocus，避免切到搜索标签时光标被抢进页面。
    final entryFocus = television ? widget.entryFocus : null;
    final field = SearchField(
      hint: tr('在 {0} 中搜索', [widget.source.name]),
      controller: _controller,
      focusNode: entryFocus ?? _focus,
      autofocus: entryFocus == null && widget.query.isEmpty,
      onChanged: _changed,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches: widget.source.searchSuggestions
          ? (query) => _repository.suggestions(widget.source.id, query)
          : null,
    );
    final tabs = _categoryTabs(context);
    if (television) {
      return Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                televisionInset,
                27,
                televisionInset,
                0,
              ),
              child: field,
            ),
            if (tabs != null) ...[const SizedBox(height: 8), tabs],
            Expanded(child: FadeSwitcher(child: _body(context))),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(padding: const EdgeInsets.only(right: 16), child: field),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: tabs == null
            ? FadeSwitcher(child: _body(context))
            : Column(
                children: [
                  tabs,
                  Expanded(child: FadeSwitcher(child: _body(context))),
                ],
              ),
      ),
    );
  }

  /// 电视 + 字母键盘模式：进入搜索页即显示专用键盘界面，左侧拼音键盘、右侧结果。
  Widget _televisionKeyboard(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final query = _controller.text;
    final tabs = _categoryTabs(context);
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              televisionInset,
              27,
              televisionInset,
              8,
            ),
            child: Container(
              height: 56,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(28),
              ),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, color: colors.primary, size: 24),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      query.isEmpty ? tr('输入剧名拼音首字母，例如 BDZC') : query,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        color: query.isEmpty ? colors.onSurfaceVariant : null,
                        letterSpacing: query.isEmpty ? null : 2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (tabs != null) tabs,
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                televisionInset,
                0,
                televisionInset,
                27,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 24,
                children: [
                  Flexible(
                    flex: 3,
                    fit: FlexFit.tight,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 560),
                        child: _searchKeys(),
                      ),
                    ),
                  ),
                  Flexible(
                    flex: 6,
                    fit: FlexFit.tight,
                    child: FadeSwitcher(child: _body(context)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchKeys() {
    const rows = ['ABCDEF', 'GHIJKL', 'MNOPQR', 'STUVWX', 'YZ1234', '567890'];
    void edit(String text) {
      _controller.text = text;
      _changed(text);
    }

    return Column(
      spacing: 8,
      children: [
        for (final (row, keys) in rows.indexed)
          Expanded(
            child: Row(
              spacing: 8,
              children: [
                for (final (column, key) in keys.split('').indexed)
                  Expanded(
                    child: _searchKey(
                      focusNode: row == 0 && column == 0
                          ? widget.entryFocus
                          : null,
                      autofocus:
                          widget.entryFocus == null && row == 0 && column == 0,
                      onPressed: () => edit(_controller.text + key),
                      child: Text(
                        key,
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: _searchKey(
                  onPressed: () {
                    final text = _controller.text;
                    if (text.isNotEmpty) {
                      edit(text.substring(0, text.length - 1));
                    }
                  },
                  child: const Icon(Icons.backspace_outlined, size: 24),
                ),
              ),
              Expanded(
                child: _searchKey(
                  onPressed: () => edit(''),
                  child: Text(tr('清空'), style: const TextStyle(fontSize: 20)),
                ),
              ),
              Expanded(
                child: _searchKey(
                  filled: true,
                  onPressed: () => _submit(_controller.text),
                  child: Text(tr('搜索'), style: const TextStyle(fontSize: 20)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _searchKey({
    required VoidCallback onPressed,
    required Widget child,
    bool autofocus = false,
    bool filled = false,
    FocusNode? focusNode,
  }) {
    final style = FilledButton.styleFrom(
      padding: EdgeInsets.zero,
      minimumSize: Size.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    );
    return FocusRing(
      radius: 10,
      child: SizedBox.expand(
        child: filled
            ? FilledButton(
                focusNode: focusNode,
                autofocus: autofocus,
                style: style,
                onPressed: onPressed,
                child: child,
              )
            : FilledButton.tonal(
                focusNode: focusNode,
                autofocus: autofocus,
                style: style,
                onPressed: onPressed,
                child: child,
              ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final television = AppScope.of(context).television;
    if (_suggestions.isNotEmpty && _controller.text.trim() != _submitted) {
      return ListView(
        dragStartBehavior: AppScope.dragStartOf(context),
        key: const ValueKey('suggest'),
        padding: television
            ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
            : const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final (index, item) in _suggestions.indexed)
            EnterOnce(
              key: ValueKey(index),
              id: item,
              played: _shownSuggestions,
              index: index,
              child: TileFocus(
                builder: (focusNode) => ListTile(
                  focusNode: focusNode,
                  leading: const Icon(Icons.search_rounded),
                  title: Text(
                    item,
                    style: television ? const TextStyle(fontSize: 20) : null,
                  ),
                  onTap: () => _submit(item),
                ),
              ),
            ),
        ],
      );
    }
    final results = _results;
    if (results == null) {
      return KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(context),
      );
    }
    if (results.items.isEmpty) {
      if (results.loading) {
        return StatusView.loading(key: ValueKey('loading'), title: tr('正在搜索'));
      }
      if (results.error.isNotEmpty) {
        return StatusView(
          key: const ValueKey('error'),
          title: tr('搜索失败'),
          message: results.error,
          icon: Icons.cloud_off_rounded,
          action: tr('重试'),
          onAction: () => results.reload(),
        );
      }
      return StatusView(
        key: const ValueKey('empty'),
        title: tr('没有找到「{0}」', [_submitted]),
        message: tr('换个关键词试试'),
        icon: Icons.search_off_rounded,
      );
    }
    final inset = television
        ? televisionInset
        : AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return ListenableBuilder(
      key: ValueKey(('results', _submitted, _category)),
      listenable: widget.store,
      builder: (context, _) => AutoLoadMore(
        feed: results,
        child: CustomScrollView(
          dragStartBehavior: AppScope.dragStartOf(context),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                television ? 16 : 8,
                inset,
                0,
              ),
              sliver: DramaSliverGrid(
                items: results.items,
                watchedOf: (drama) => widget.store.watched(drama.id) != null,
                autofocus: television,
                onOpen: _open,
                onMore: (drama) => quickFollow(context, widget.store, drama),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television ? 27 : 16,
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: results)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _recent(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      return FadeSwitcher(child: _recentContent(context, recent));
    },
  );

  Widget _recentContent(BuildContext context, List<String> recent) {
    if (recent.isEmpty) {
      return StatusView(
        key: const ValueKey('empty'),
        title: tr('在 {0} 中搜索', [widget.source.name]),
        message: tr('输入剧名或关键词'),
        icon: Icons.search_rounded,
      );
    }
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    return ListView(
      dragStartBehavior: AppScope.dragStartOf(context),
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('最近搜索'),
                style:
                    (television
                            ? theme.textTheme.titleLarge
                            : theme.textTheme.titleSmall)
                        ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            FocusRing(
              radius: 999,
              child: TextButton(
                onPressed: () => widget.store.clearRecentSearches().catchError(
                  (Object _) {},
                ),
                child: Text(
                  tr('清空'),
                  style: television ? const TextStyle(fontSize: 18) : null,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        AnimatedSize(
          duration: Motion.of(context, Motion.medium),
          curve: Motion.enter,
          alignment: Alignment.topLeft,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final query in recent)
                FocusRing(
                  radius: 8,
                  child: GestureDetector(
                    onLongPress: () => _forget(query),
                    onSecondaryTap: () => _forget(query),
                    child: ActionChip(
                      avatar: Icon(
                        Icons.history_rounded,
                        size: television ? 22 : 16,
                      ),
                      label: Text(
                        query,
                        style: television
                            ? const TextStyle(fontSize: 19)
                            : null,
                      ),
                      onPressed: () => _submit(query),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
