import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/theme/app_theme.dart';
import 'package:mekuru/shared/utils/haptics.dart';

/// A horizontally scrolling selector for the default library and user-created
/// library categories. Long-press a label to manage it; drag the grip to sort.
class LibraryCategoryStrip extends ConsumerWidget {
  const LibraryCategoryStrip({
    super.key,
    required this.selectedId,
    required this.onSelected,
    required this.onCreated,
    this.reorderMode = false,
  });

  final int? selectedId;
  final ValueChanged<int?> onSelected;
  final ValueChanged<int> onCreated;
  final bool reorderMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(libraryCategoriesProvider);
    final savedOrder = ref.watch(libraryCategoryOrderProvider);
    final handlesVisible = ref.watch(libraryCategoryHandlesVisibleProvider);
    final libraries = orderedLibraryPages(categories, savedOrder);
    final mainLibraryName = ref.watch(mainLibraryNameProvider);
    final l10n = context.l10n;
    return SizedBox(
      height: 54,
      child: Row(
        children: [
          Expanded(
            child: ReorderableListView.builder(
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              padding: const EdgeInsets.only(left: 12, top: 6, bottom: 6),
              itemCount: libraries.length,
              onReorder: (oldIndex, newIndex) {
                final reordered = [...libraries];
                if (newIndex > oldIndex) newIndex--;
                final moved = reordered.removeAt(oldIndex);
                reordered.insert(newIndex, moved);
                ref.read(libraryCategoryOrderProvider.notifier).setOrder([
                  for (final library in reordered) library?.id ?? 0,
                ]);
              },
              itemBuilder: (context, index) {
                final category = libraries[index];
                final chip = ChoiceChip(
                  label: Text(
                    category == null
                        ? mainLibraryName ?? l10n.librarySpaceDefault
                        : libraryCategoryTitle(category),
                  ),
                  selected: selectedId == category?.id,
                  onSelected: (_) {
                    if (!reorderMode) onSelected(category?.id);
                  },
                );
                return Padding(
                  key: ValueKey(
                    category == null
                        ? 'main-library'
                        : 'library-category-${category.id}',
                  ),
                  padding: const EdgeInsets.only(right: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (reorderMode)
                        ReorderableDelayedDragStartListener(
                          index: index,
                          child: chip,
                        )
                      else
                        GestureDetector(
                          onLongPressStart:
                              (details) => unawaited(
                                _showMenu(
                                  context,
                                  ref,
                                  details.globalPosition,
                                  category: category,
                                ),
                              ),
                          child: chip,
                        ),
                      if (handlesVisible && !reorderMode)
                        ReorderableDragStartListener(
                          index: index,
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 2),
                            child: Icon(Icons.drag_indicator, size: 20),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          IconButton(
            tooltip: l10n.librarySpaceCreate,
            onPressed: () => _create(context, ref),
            icon: Icon(
              Icons.add_circle_outline,
              color: Theme.of(context).colorScheme.accentForeground,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    Offset globalPosition, {
    required Collection? category,
  }) async {
    AppHaptics.light();
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<_CategoryAction>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: _CategoryAction.rename,
          child: Text(context.l10n.librarySpaceRename),
        ),
        if (category != null)
          PopupMenuItem(
            value: _CategoryAction.delete,
            child: Text(context.l10n.librarySpaceDelete),
          ),
      ],
    );
    if (action == null || !context.mounted) return;

    if (action == _CategoryAction.delete && category != null) {
      await _delete(context, ref, category);
    } else if (category == null) {
      await _renameMainLibrary(context, ref);
    } else {
      await _rename(context, ref, category);
    }
  }

  Future<void> _renameMainLibrary(BuildContext context, WidgetRef ref) async {
    final name = await _promptLibraryName(
      context,
      title: context.l10n.librarySpaceRename,
      initial:
          ref.read(mainLibraryNameProvider) ?? context.l10n.librarySpaceDefault,
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    ref.read(mainLibraryNameProvider.notifier).setName(name);
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    AppHaptics.light();
    final name = await _promptLibraryName(
      context,
      title: context.l10n.librarySpaceCreate,
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    try {
      final currentOrder = [
        for (final library in orderedLibraryPages(
          ref.read(libraryCategoriesProvider),
          ref.read(libraryCategoryOrderProvider),
        ))
          library?.id ?? 0,
      ];
      final id = await ref
          .read(collectionRepositoryProvider)
          .createLibraryCategory(name);
      ref.read(libraryCategoryOrderProvider.notifier).setOrder([
        ...currentOrder,
        id,
      ]);
      ref.invalidate(collectionsProvider);
      await ref.read(collectionsProvider.future);
      if (!context.mounted) return;
      onCreated(id);
    } on StateError {
      _showDuplicateName(context);
    }
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    Collection category,
  ) async {
    AppHaptics.light();
    final name = await _promptLibraryName(
      context,
      title: context.l10n.librarySpaceRename,
      initial: libraryCategoryTitle(category),
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    try {
      await ref
          .read(collectionRepositoryProvider)
          .renameLibraryCategory(category.id, name);
    } on StateError {
      _showDuplicateName(context);
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    Collection category,
  ) async {
    AppHaptics.light();
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(l10n.librarySpaceDelete),
            content: Text(l10n.librarySpaceDeleteBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.commonCancel),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(l10n.commonDelete),
              ),
            ],
          ),
    );
    if (confirmed != true || !context.mounted) return;
    await ref.read(collectionRepositoryProvider).deleteCollection(category.id);
    ref
        .read(libraryCategoryOrderProvider.notifier)
        .setOrder(
          ref
              .read(libraryCategoryOrderProvider)
              .where((id) => id != category.id)
              .toList(),
        );
    if (selectedId == category.id) onSelected(null);
  }

  Future<String?> _promptLibraryName(
    BuildContext context, {
    required String title,
    String initial = '',
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(title),
            content: TextField(
              controller: controller,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: context.l10n.librarySpaceNameLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(context.l10n.commonCancel),
              ),
              TextButton(
                onPressed:
                    () =>
                        Navigator.of(dialogContext).pop(controller.text.trim()),
                child: Text(context.l10n.commonSave),
              ),
            ],
          ),
    );
  }

  void _showDuplicateName(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.librarySpaceNameExists)),
    );
  }
}

enum _CategoryAction { rename, delete }

/// Lets selected books move into one library. A null target returns them to
/// the default library while preserving any ordinary collection folders.
Future<void> showLibraryAssignmentSheet(
  BuildContext context,
  Set<int> bookIds,
) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (_) => _LibraryAssignmentSheet(bookIds: bookIds),
  );
}

class _LibraryAssignmentSheet extends ConsumerWidget {
  const _LibraryAssignmentSheet({required this.bookIds});

  final Set<int> bookIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(libraryCategoriesProvider);
    final mainLibraryName = ref.watch(mainLibraryNameProvider);
    final repository = ref.read(collectionRepositoryProvider);

    Future<void> moveTo(int? categoryId) async {
      AppHaptics.light();
      await repository.assignBooksToLibrary(
        bookIds: bookIds,
        targetLibraryId: categoryId,
      );
      if (context.mounted) Navigator.of(context).pop();
    }

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(title: Text(context.l10n.librarySpaceMoveAction)),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.auto_stories_outlined),
            title: Text(mainLibraryName ?? context.l10n.librarySpaceDefault),
            onTap: () => moveTo(null),
          ),
          for (final category in categories)
            ListTile(
              leading: const Icon(Icons.library_books_outlined),
              title: Text(libraryCategoryTitle(category)),
              onTap: () => moveTo(category.id),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
