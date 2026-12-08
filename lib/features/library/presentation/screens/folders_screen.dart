import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/library/data/services/linked_library_folder_sync.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/library/presentation/widgets/large_epub_import_warning.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Import page for image folders and multiple book/archive files.
class FoldersScreen extends ConsumerStatefulWidget {
  const FoldersScreen({super.key});

  @override
  ConsumerState<FoldersScreen> createState() => _FoldersScreenState();
}

class _FoldersScreenState extends ConsumerState<FoldersScreen> {
  bool _selectingFolders = false;
  List<LinkedLibraryFolder> _linkedRoots = const [];
  AndroidSafDirectoryAccess? _browserAccess;
  AndroidSafDirectoryAccess? _browserLinkAccess;
  bool _browserLinkMode = false;
  String? _browserLocalRoot;
  String? _browserRootName;
  String _browserRelativePath = '';
  List<_FolderBrowserEntry> _browserEntries = const [];
  bool _browserLoading = false;
  String? _folderScanItem;
  DateTime _lastScanStatusUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    unawaited(_loadLinkedRoots());
  }

  Future<void> _loadLinkedRoots() async {
    final roots = await ref.read(linkedLibraryFolderSyncProvider).loadFolders();
    if (mounted) setState(() => _linkedRoots = roots);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final importState = ref.watch(bookImportProvider);
    final busy = _selectingFolders || importState.isImporting;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.foldersTitle)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          if (importState.isImporting) ...[
            LinearProgressIndicator(value: importState.progress),
            if (importState.batchTotal != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 8),
                child: Text(
                  l10n.libraryBatchImportProgress(
                    current: importState.batchCurrent ?? 0,
                    total: importState.batchTotal!,
                  ),
                  style: theme.textTheme.labelSmall,
                ),
              ),
          ],
          if (_selectingFolders && !importState.isImporting)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const LinearProgressIndicator(),
                if (_folderScanItem != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 8),
                    child: Text(
                      _folderScanItem!,
                      style: theme.textTheme.labelSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          if (importState.isImporting && importState.currentFileName != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: Text(
                importState.currentFileName!,
                style: theme.textTheme.labelSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (importState.error != null)
            _messageCard(
              context,
              icon: Icons.error_outline,
              message: importState.error!(l10n),
              color: theme.colorScheme.errorContainer,
              foreground: theme.colorScheme.onErrorContainer,
              onDismiss:
                  () => ref.read(bookImportProvider.notifier).clearState(),
            ),
          if (importState.successMessage != null)
            _messageCard(
              context,
              icon: Icons.check_circle_outline,
              message: importState.successMessage!(l10n),
              color: theme.colorScheme.secondaryContainer,
              foreground: theme.colorScheme.onSecondaryContainer,
              onDismiss:
                  () => ref.read(bookImportProvider.notifier).clearState(),
            ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.link_outlined),
              title: Text(l10n.foldersLinkBooksFolderTitle),
              subtitle: Text(l10n.foldersLinkBooksFolderSubtitle),
              trailing: const Icon(Icons.chevron_right),
              enabled: !busy,
              onTap:
                  busy || _browserLoading
                      ? null
                      : () => _openFolderBrowser(linkMode: true),
            ),
          ),
          if (_linkedRoots.isNotEmpty)
            _buildLinkedRootsCard(context, busy: busy),
          Card(
            child: ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: Text(l10n.foldersBrowseTitle),
              subtitle: Text(l10n.foldersBrowseSubtitle),
              trailing: const Icon(Icons.chevron_right),
              enabled: !busy && !_browserLoading,
              onTap:
                  busy || _browserLoading
                      ? null
                      : () => _openFolderBrowser(
                        linkMode:
                            Platform.isAndroid || Platform.isLinux,
                      ),
            ),
          ),
          if (_browserRootName != null)
            _buildFolderBrowserCard(context, busy: busy),
          Card(
            child: ListTile(
              leading: const Icon(Icons.folder_copy_outlined),
              title: Text(l10n.foldersImageImportTitle),
              subtitle: Text(l10n.foldersImageImportSubtitle),
              trailing: const Icon(Icons.chevron_right),
              enabled: !busy,
              onTap: busy ? null : _importImageFolders,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: Text(
              l10n.foldersImageImportHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.library_add_check_outlined),
              title: Text(l10n.foldersBooksFolderImportTitle),
              subtitle: Text(l10n.foldersBooksFolderImportSubtitle),
              trailing: const Icon(Icons.chevron_right),
              enabled: !busy,
              onTap: busy ? null : _importBooksFolder,
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: Text(l10n.foldersFileImportTitle),
              subtitle: Text(l10n.foldersFileImportSubtitle),
              trailing: const Icon(Icons.chevron_right),
              enabled: !busy,
              onTap: busy ? null : _importFiles,
            ),
          ),
        ],
      ),
    );
  }

  Widget _messageCard(
    BuildContext context, {
    required IconData icon,
    required String message,
    required Color color,
    required Color foreground,
    required VoidCallback onDismiss,
  }) => Card(
    color: color,
    child: ListTile(
      leading: Icon(icon, color: foreground),
      title: Text(message, style: TextStyle(color: foreground)),
      trailing: IconButton(
        icon: Icon(Icons.close, color: foreground),
        tooltip: context.l10n.commonClose,
        onPressed: onDismiss,
      ),
    ),
  );

  Widget _buildLinkedRootsCard(BuildContext context, {required bool busy}) {
    final l10n = context.l10n;
    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: Text(l10n.foldersLinkedSourcesTitle),
            subtitle: Text(l10n.foldersLinkedSourcesSubtitle),
          ),
          for (final root in _linkedRoots)
            ListTile(
              dense: true,
              leading: const Icon(Icons.folder_special_outlined),
              title: Text(root.rootName),
              trailing: IconButton(
                tooltip: l10n.foldersStopAutoSync,
                onPressed: busy ? null : () => _stopLinkedFolderSync(root),
                icon: const Icon(Icons.link_off_outlined),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _stopLinkedFolderSync(LinkedLibraryFolder folder) async {
    await ref.read(linkedLibraryFolderSyncProvider).unregister(folder.key);
    await _loadLinkedRoots();
    if (mounted) {
      _showMessage(
        context.l10n.foldersAutoSyncStopped(folder: folder.rootName),
      );
    }
  }

  Widget _buildFolderBrowserCard(BuildContext context, {required bool busy}) {
    final l10n = context.l10n;
    final currentPath =
        _browserRelativePath.isEmpty
            ? _browserRootName!
            : p.posix.join(_browserRootName!, _browserRelativePath);
    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.folder_open),
            title: Text(
              currentPath,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              tooltip: context.l10n.commonClose,
              onPressed:
                  busy || _browserLoading
                      ? null
                      : () => setState(() {
                        _browserAccess = null;
                        _browserLinkAccess = null;
                        _browserLocalRoot = null;
                        _browserRootName = null;
                        _browserRelativePath = '';
                        _browserEntries = const [];
                      }),
              icon: const Icon(Icons.close),
            ),
          ),
          if (_browserRelativePath.isNotEmpty)
            ListTile(
              dense: true,
              leading: const Icon(Icons.arrow_upward),
              title: Text(l10n.foldersParentFolder),
              onTap: busy || _browserLoading ? null : _navigateToParentFolder,
            ),
          if (_browserLoading) const LinearProgressIndicator(),
          if (!_browserLoading && _browserEntries.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(l10n.foldersFolderEmpty),
            ),
          for (final entry in _browserEntries)
            ListTile(
              dense: true,
              leading: Icon(
                entry.isDirectory
                    ? Icons.folder_outlined
                    : _folderEntryIcon(entry.name),
              ),
              title: Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle:
                  entry.isDirectory ? null : Text(_folderEntrySubtitle(entry)),
              trailing:
                  entry.isDirectory
                      ? const Icon(Icons.chevron_right)
                      : (_browserLinkMode
                          ? _canLinkBrowserFile(entry)
                          : _canImportBrowserFile(entry))
                      ? IconButton(
                        tooltip:
                            _browserLinkMode
                                ? context.l10n.foldersLinkFile
                                : context.l10n.commonImport,
                        onPressed:
                            busy || _browserLoading
                                ? null
                                : () =>
                                    _browserLinkMode
                                        ? _linkBrowserEntry(entry)
                                        : _importBrowserEntry(entry),
                        icon: Icon(
                          _browserLinkMode
                              ? Icons.link
                              : Icons.add_circle_outline,
                        ),
                      )
                      : null,
              onTap:
                  busy || _browserLoading
                      ? null
                      : () => _openBrowserEntry(entry),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_browserLinkMode) ...[
                  FilledButton.icon(
                    onPressed:
                        busy || _browserLoading
                            ? null
                            : _linkCurrentBrowserFolder,
                    icon: const Icon(Icons.link),
                    label: Text(l10n.foldersLinkCurrentFolder),
                  ),
                  const SizedBox(height: 8),
                ],
                if (!_browserLinkMode)
                  OutlinedButton.icon(
                    onPressed:
                        busy || _browserLoading
                            ? null
                            : _importCurrentBrowserFolder,
                    icon: const Icon(Icons.library_add_outlined),
                    label: Text(l10n.foldersAddCurrentFolder),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _ensureAllFilesAccess() async {
    if (await AndroidSafService.hasAllFilesAccess()) return true;
    if (!mounted) return false;
    final openSettings = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(dialogContext.l10n.foldersAllFilesAccessTitle),
            content: Text(dialogContext.l10n.foldersAllFilesAccessBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(dialogContext.l10n.commonCancel),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(dialogContext.l10n.foldersAllFilesAccessAllow),
              ),
            ],
          ),
    );
    if (!mounted || openSettings != true) return false;
    final granted = await AndroidSafService.requestAllFilesAccess();
    if (granted) return true;
    if (mounted) {
      _showMessage(
        context.l10n.libraryCouldNotReadFolder(
          details: context.l10n.foldersAllFilesAccessBody,
        ),
      );
    }
    return false;
  }

  Future<void> _openFolderBrowser({bool linkMode = false}) async {
    final selectedFolderName = context.l10n.librarySelectedFolder;
    setState(() => _browserLoading = true);
    try {
      if (Platform.isAndroid) {
        if (linkMode && !await _ensureAllFilesAccess()) return;
        final access = await AndroidSafService.pickDirectory();
        if (access == null) return;
        _browserRootName = _folderNameFromTreeId(
          access.treeDocumentId,
          fallback: selectedFolderName,
        );
        if (linkMode) {
          final directPath = await AndroidSafService.filePathForTree(
            access.treeUri,
          );
          if (directPath == null) {
            throw StateError(context.l10n.foldersAllFilesAccessBody);
          }
          _browserAccess = null;
          _browserLinkAccess = access;
          _browserLocalRoot = directPath;
        } else {
          _browserAccess = access;
          _browserLinkAccess = null;
          _browserLocalRoot = null;
        }
      } else if (Platform.isIOS) {
        if (linkMode) {
          if (mounted) _showMessage(context.l10n.foldersLinkAndroidOnly);
          return;
        }
        final path = await const MethodChannel(
          'mekuru/ios_files',
        ).invokeMethod<String>('pickFolder');
        if (path == null) return;
        _browserAccess = null;
        _browserLinkAccess = null;
        _browserLocalRoot = path;
        _browserRootName = p.basename(p.normalize(path));
        if (_browserRootName!.isEmpty || _browserRootName == p.separator) {
          _browserRootName = selectedFolderName;
        }
      } else if (Platform.isLinux) {
        final path = await FilePicker.getDirectoryPath();
        if (path == null) return;
        _browserAccess = null;
        _browserLinkAccess = null;
        _browserLocalRoot = path;
        _browserRootName = p.basename(p.normalize(path));
        if (_browserRootName!.isEmpty || _browserRootName == p.separator) {
          _browserRootName = selectedFolderName;
        }
      } else {
        return;
      }
      _browserLinkMode = linkMode;
      _browserRelativePath = '';
      await _readBrowserDirectory();
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      if (mounted) setState(() => _browserLoading = false);
    }
  }

  Future<void> _linkCurrentBrowserFolder() async {
    final access = _browserLinkAccess;
    final rootPath = _browserLocalRoot;
    if (!_browserLinkMode || rootPath == null) return;
    _beginFolderImport();
    try {
      final sourcePath =
          _browserRelativePath.isEmpty
              ? rootPath
              : p.join(rootPath, _browserRelativePath);
      if (!await Directory(sourcePath).exists()) {
        throw FileSystemException(
          'The selected folder is no longer available.',
          sourcePath,
        );
      }
      await ref.read(collectionsProvider.future);
      final selectedLibraryId = _selectedLibraryTargetId();
      final added = await ref
          .read(linkedLibraryFolderSyncProvider)
          .register(
            LinkedLibraryFolder(
              treeUri: access?.treeUri ?? Uri.file(sourcePath).toString(),
              rootName: p.basename(sourcePath),
              sourcePath: sourcePath,
              targetLibraryId: selectedLibraryId,
            ),
            onProgress: _reportFolderScan,
          );
      await _loadLinkedRoots();
      if (mounted) {
        _showMessage(
          added == 0
              ? context.l10n.foldersNoNewLinkedBooks
              : context.l10n.foldersLinkedBooks(count: added),
        );
      }
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      _endFolderImport();
    }
  }

  int? _selectedLibraryTargetId() {
    final categories = ref.read(libraryCategoriesProvider);
    final selectedLibraryId = ref.read(activeLibraryCategoryProvider);
    return categories.any((category) => category.id == selectedLibraryId)
        ? selectedLibraryId
        : null;
  }

  Future<void> _loadBrowserDirectory() async {
    setState(() => _browserLoading = true);
    try {
      await _readBrowserDirectory();
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      if (mounted) setState(() => _browserLoading = false);
    }
  }

  Future<void> _readBrowserDirectory() async {
    final access = _browserAccess;
    final localRoot = _browserLocalRoot;
    final entries = <_FolderBrowserEntry>[];
    if (localRoot != null) {
      final path =
          _browserRelativePath.isEmpty
              ? localRoot
              : p.join(localRoot, _browserRelativePath);
      final entities = await Directory(path).list(followLinks: false).toList();
      for (final entity in entities) {
        if (entity is Link) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        if (entity is Directory) {
          entries.add(
            _FolderBrowserEntry(
              name: name,
              isDirectory: true,
              localPath: entity.path,
            ),
          );
        } else if (entity is File) {
          entries.add(
            _FolderBrowserEntry(
              name: name,
              isDirectory: false,
              localPath: entity.path,
              size: await entity.length(),
            ),
          );
        }
      }
    } else if (access != null) {
      final relativePath = _browserRelativePath;
      final names = await AndroidSafService.listNamesInTreeDir(
        access.treeUri,
        relativePath: relativePath,
      );
      final files = await AndroidSafService.listFilesInTreeDir(
        access.treeUri,
        relativePath,
      );
      final filesByName = {for (final file in files) file.name: file};
      for (final name in names.toSet()) {
        if (name.startsWith('.') || name == '.' || name == '..') continue;
        final file = filesByName[name];
        entries.add(
          _FolderBrowserEntry(
            name: name,
            isDirectory: file == null,
            safFile: file,
            size: file?.size,
          ),
        );
      }
    }
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    if (mounted) setState(() => _browserEntries = entries);
  }

  Future<void> _openBrowserEntry(_FolderBrowserEntry entry) async {
    if (entry.isDirectory) {
      setState(() {
        _browserRelativePath =
            Platform.isAndroid
                ? p.posix.join(_browserRelativePath, entry.name)
                : p.join(_browserRelativePath, entry.name);
      });
      await _loadBrowserDirectory();
    } else if (_browserLinkMode && _canLinkBrowserFile(entry)) {
      await _linkBrowserEntry(entry);
    } else if (_canImportBrowserFile(entry)) {
      await _importBrowserEntry(entry);
    }
  }

  Future<void> _navigateToParentFolder() async {
    final parent =
        Platform.isAndroid
            ? p.posix.dirname(_browserRelativePath)
            : p.dirname(_browserRelativePath);
    setState(() => _browserRelativePath = parent == '.' ? '' : parent);
    await _loadBrowserDirectory();
  }

  Future<void> _importCurrentBrowserFolder() async {
    final access = _browserAccess;
    final localRoot = _browserLocalRoot;
    if (access == null && localRoot == null) return;
    _beginFolderImport();
    try {
      await _stageAndImportBooks(
        rootLibraryName:
            _browserRelativePath.isEmpty
                ? _browserRootName
                : p.posix.basename(_browserRelativePath),
        scan:
            (stagedBooksRoot) =>
                access != null
                    ? _copySafBooksDirectory(
                      access,
                      stagedBooksRoot,
                      relativePath: _browserRelativePath,
                      onProgress: _reportFolderScan,
                    )
                    : _copyLocalBooksDirectory(
                      Directory(
                        _browserRelativePath.isEmpty
                            ? localRoot!
                            : p.join(localRoot!, _browserRelativePath),
                      ),
                      stagedBooksRoot,
                      relativePath: '',
                      onProgress: _reportFolderScan,
                    ),
      );
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      _endFolderImport();
    }
  }

  Future<void> _importBrowserEntry(_FolderBrowserEntry entry) async {
    if (CbzParser.isImageFile(entry.name)) {
      await _importCurrentBrowserFolder();
      return;
    }
    final sourcePath = entry.localPath;
    final safFile = entry.safFile;
    String? temporaryPath;
    _beginFolderImport(item: entry.name);
    try {
      final path = sourcePath ?? await _copyBrowserFileToTemporary(safFile!);
      if (sourcePath == null) temporaryPath = path;
      await ref.read(bookImportProvider.notifier).importFiles([
        path,
      ], format: _formatForFile(path));
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      if (temporaryPath != null) {
        try {
          await File(temporaryPath).delete();
        } catch (_) {
          // The temporary document is removed when possible.
        }
      }
      _endFolderImport();
    }
  }

  Future<void> _linkBrowserEntry(_FolderBrowserEntry entry) async {
    final path = entry.localPath;
    if (path == null || !_canLinkBrowserFile(entry)) return;
    _beginFolderImport(item: entry.name);
    try {
      await ref.read(collectionsProvider.future);
      final added = await ref
          .read(linkedLibraryFolderSyncProvider)
          .linkExternalFile(path, targetLibraryId: _selectedLibraryTargetId());
      if (mounted) {
        _showMessage(
          added == 0
              ? context.l10n.foldersNoNewLinkedBooks
              : context.l10n.foldersLinkedBooks(count: added),
        );
      }
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      _endFolderImport();
    }
  }

  bool _canLinkBrowserFile(_FolderBrowserEntry entry) =>
      !entry.isDirectory &&
      (_isBookArchive(entry.name) ||
          const {
            '.epub',
            '.txt',
            '.pdf',
          }.contains(p.extension(entry.name).toLowerCase()) ||
          CbzParser.isImageFile(entry.name));

  Future<String> _copyBrowserFileToTemporary(SafTreeFile file) async {
    final temporary = await getTemporaryDirectory();
    final target = File(
      p.join(
        temporary.path,
        'folder_browser_${DateTime.now().microsecondsSinceEpoch}_${p.basename(file.name)}',
      ),
    );
    await AndroidSafService.copyUriToFile(file.uri, target.path);
    return target.path;
  }

  bool _canImportBrowserFile(_FolderBrowserEntry entry) =>
      !entry.isDirectory &&
      (_isBookArchive(entry.name) || CbzParser.isImageFile(entry.name));

  IconData _folderEntryIcon(String name) {
    final extension = p.extension(name).toLowerCase();
    if (extension == '.epub') return Icons.menu_book_outlined;
    if (extension == '.txt') return Icons.text_snippet_outlined;
    if (extension == '.pdf') return Icons.picture_as_pdf_outlined;
    if (isKindleBookPath(name)) return Icons.menu_book_outlined;
    if (CbzParser.isImageFile(name)) return Icons.image_outlined;
    return Icons.archive_outlined;
  }

  String _folderEntrySubtitle(_FolderBrowserEntry entry) {
    final extension = p.extension(entry.name).toUpperCase();
    final size = entry.size;
    if (size == null || size < 0) return extension;
    final sizeLabel =
        size >= 1024 * 1024
            ? '${(size / (1024 * 1024)).toStringAsFixed(1)} MB'
            : '${(size / 1024).ceil()} KB';
    return '$extension · $sizeLabel';
  }

  Future<void> _importFiles() async {
    FilePickerResult? result;
    try {
      // The platform picker allows multiple selections by default.
      result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'epub',
          'txt',
          'mobi',
          'prc',
          'azw',
          'azw3',
          'kf8',
          'pdf',
          'zip',
          'cbz',
          'cbr',
          'rar',
          'cb7',
          '7z',
          'lzh',
          'lha',
        ],
      );
    } on PlatformException catch (error) {
      if (error.code == 'already_active' || error.code == 'unknown_activity') {
        return;
      }
      if (error.code == 'file_picker_error' &&
          (error.message?.contains('File name too long') ?? false)) {
        if (mounted) {
          _showMessage(context.l10n.libraryFileNameTooLong);
        }
        return;
      }
      rethrow;
    }

    if (result == null) return;
    final paths = result.files.map((file) => file.path).nonNulls.toList();
    if (paths.isEmpty) return;
    final epubPaths =
        paths
            .where((path) => p.extension(path).toLowerCase() == '.epub')
            .toList();
    if (epubPaths.isNotEmpty &&
        !await confirmLargeEpubImportOnLowRamDevice(context, epubPaths)) {
      return;
    }
    if (!mounted) return;
    await ref
        .read(bookImportProvider.notifier)
        .importFiles(paths, format: 'epub', formatForPath: _formatForFile);
  }

  String _formatForFile(String path) => switch (p
      .extension(path)
      .toLowerCase()) {
    '.txt' => 'txt',
    '.mobi' || '.prc' || '.azw' || '.azw3' || '.kf8' => 'kindle',
    '.pdf' => 'pdf',
    '.zip' ||
    '.cbz' ||
    '.cbr' ||
    '.rar' ||
    '.cb7' ||
    '.7z' ||
    '.lzh' ||
    '.lha' => 'cbz',
    _ => 'epub',
  };

  /// Imports every supported book under any selected folder, regardless of
  /// its name. Archives remain individual books; image directories are each
  /// imported once as manga books.
  Future<void> _importBooksFolder() async {
    _beginFolderImport();
    try {
      AndroidSafDirectoryAccess? access;
      Directory? localRoot;
      String? rootLibraryName;
      if (Platform.isAndroid) {
        access = await AndroidSafService.pickDirectory();
        if (access == null) return;
        rootLibraryName = _folderNameFromTreeId(
          access.treeDocumentId,
          fallback: '',
        );
      } else if (Platform.isIOS) {
        final sourcePath = await const MethodChannel(
          'mekuru/ios_files',
        ).invokeMethod<String>('pickFolder');
        if (sourcePath == null) return;
        localRoot = Directory(sourcePath);
        rootLibraryName = p.basename(p.normalize(sourcePath));
      } else if (Platform.isLinux) {
        final sourcePath = await FilePicker.getDirectoryPath();
        if (sourcePath == null) return;
        localRoot = Directory(sourcePath);
        rootLibraryName = p.basename(p.normalize(sourcePath));
      } else {
        return;
      }
      await _stageAndImportBooks(
        rootLibraryName: rootLibraryName,
        scan:
            (stagedBooksRoot) =>
                access != null
                    ? _copySafBooksDirectory(
                      access,
                      stagedBooksRoot,
                      relativePath: '',
                      onProgress: _reportFolderScan,
                    )
                    : _copyLocalBooksDirectory(
                      localRoot!,
                      stagedBooksRoot,
                      relativePath: '',
                      onProgress: _reportFolderScan,
                    ),
      );
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      _endFolderImport();
    }
  }

  Future<void> _stageAndImportBooks({
    String? rootLibraryName,
    required Future<_BooksFolderScanNode> Function(Directory stagedBooksRoot)
    scan,
  }) async {
    Directory? stagingRoot;
    try {
      final temporary = await getTemporaryDirectory();
      stagingRoot = Directory(
        p.join(
          temporary.path,
          'books_folder_import_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await stagingRoot.create(recursive: true);
      final stagedBooksRoot = Directory(p.join(stagingRoot.path, 'books'));
      await stagedBooksRoot.create(recursive: true);

      final root = await scan(stagedBooksRoot);
      final bookPaths = <String>[];
      _collectArchives(root: root, bookPaths: bookPaths);
      if (root.directImages) {
        bookPaths.add(
          _stagedDirectory(stagedBooksRoot, root.relativePath).path,
        );
      } else {
        for (final category in root.children) {
          _collectImageBookPaths(
            category,
            stagedBooksRoot,
            bookPaths,
            depth: 1,
          );
        }
      }
      final uniqueBookPaths = bookPaths.toSet().toList()..sort();
      if (uniqueBookPaths.isEmpty) {
        if (mounted) _showMessage(context.l10n.foldersNoBooks);
        return;
      }

      await ref.read(collectionsProvider.future);
      final libraryIdsByName = {
        for (final category in ref.read(libraryCategoriesProvider))
          libraryCategoryTitle(category).trim().toLowerCase(): category.id,
      };
      final epubs = [
        for (final path in uniqueBookPaths)
          if (p.extension(path).toLowerCase() == '.epub') path,
      ];
      if (epubs.isNotEmpty &&
          !await confirmLargeEpubImportOnLowRamDevice(context, epubs)) {
        return;
      }
      if (!mounted) return;
      await ref
          .read(bookImportProvider.notifier)
          .importFiles(
            uniqueBookPaths,
            format: 'epub',
            formatForPath: (path) {
              if (Directory(path).existsSync()) return 'manga_folder';
              return _formatForFile(path);
            },
            targetLibraryIdForPath: (path) {
              final relative = p.relative(path, from: stagedBooksRoot.path);
              final firstFolder = relative.split(p.separator).first;
              return libraryIdsByName[firstFolder.toLowerCase()] ??
                  (rootLibraryName == null
                      ? null
                      : libraryIdsByName[rootLibraryName.trim().toLowerCase()]);
            },
          );
    } finally {
      if (stagingRoot != null) {
        try {
          if (await stagingRoot.exists()) {
            await stagingRoot.delete(recursive: true);
          }
        } catch (_) {
          // Temporary import staging is best-effort cleanup.
        }
      }
    }
  }

  void _beginFolderImport({String? item}) {
    if (!mounted) return;
    setState(() {
      _selectingFolders = true;
      _folderScanItem = item;
    });
  }

  void _endFolderImport() {
    if (!mounted) return;
    setState(() {
      _selectingFolders = false;
      _folderScanItem = null;
    });
  }

  void _reportFolderScan(String item) {
    if (!mounted) return;
    final now = DateTime.now();
    if (_folderScanItem != null &&
        now.difference(_lastScanStatusUpdate).inMilliseconds < 300) {
      return;
    }
    _lastScanStatusUpdate = now;
    setState(() => _folderScanItem = item.isEmpty ? '/' : item);
  }

  Future<_BooksFolderScanNode> _copyLocalBooksDirectory(
    Directory source,
    Directory stagingRoot, {
    required String relativePath,
    void Function(String item)? onProgress,
  }) async {
    onProgress?.call(relativePath);
    final node = _BooksFolderScanNode(relativePath: relativePath);
    final entities = await source.list(followLinks: false).toList();
    entities.sort(
      (a, b) => p
          .basename(a.path)
          .toLowerCase()
          .compareTo(p.basename(b.path).toLowerCase()),
    );

    for (final entity in entities) {
      if (entity is Link) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      final childRelative =
          relativePath.isEmpty ? name : p.posix.join(relativePath, name);
      if (entity is File) {
        final extension = p.extension(name).toLowerCase();
        final isArchive = _isBookArchive(name);
        final isImage = CbzParser.isImageFile(name);
        if (!isArchive && !isImage && extension != '.mokuro') continue;
        onProgress?.call(childRelative);
        final target = _stagedFile(stagingRoot, childRelative);
        await target.parent.create(recursive: true);
        await entity.copy(target.path);
        if (isArchive) {
          node.directArchives = true;
          node.archivePaths.add(target.path);
        }
        if (isImage) node.directImages = true;
      } else if (entity is Directory) {
        final child = await _copyLocalBooksDirectory(
          entity,
          stagingRoot,
          relativePath: childRelative,
          onProgress: onProgress,
        );
        node.children.add(child);
      }
    }
    node.finish();
    return node;
  }

  Future<_BooksFolderScanNode> _copySafBooksDirectory(
    AndroidSafDirectoryAccess access,
    Directory stagingRoot, {
    required String relativePath,
    void Function(String item)? onProgress,
  }) async {
    onProgress?.call(relativePath);
    final node = _BooksFolderScanNode(relativePath: relativePath);
    final names = await AndroidSafService.listNamesInTreeDir(
      access.treeUri,
      relativePath: relativePath,
    );
    final files = await AndroidSafService.listFilesInTreeDir(
      access.treeUri,
      relativePath,
    );
    final filesByName = {for (final file in files) file.name: file};

    for (final file in files) {
      final name = file.name;
      if (name.startsWith('.')) continue;
      final extension = p.extension(name).toLowerCase();
      final isArchive = _isBookArchive(name);
      final isImage = CbzParser.isImageFile(name);
      if (!isArchive && !isImage && extension != '.mokuro') continue;
      onProgress?.call(
        relativePath.isEmpty ? name : p.posix.join(relativePath, name),
      );
      final childRelative =
          relativePath.isEmpty ? name : p.posix.join(relativePath, name);
      final target = _stagedFile(stagingRoot, childRelative);
      await target.parent.create(recursive: true);
      await AndroidSafService.copyUriToFile(file.uri, target.path);
      if (isArchive) {
        node.directArchives = true;
        node.archivePaths.add(target.path);
      }
      if (isImage) node.directImages = true;
    }

    for (final name in names) {
      if (name.startsWith('.') || filesByName.containsKey(name)) continue;
      if (name.isEmpty || name == '.' || name == '..' || name.contains('/')) {
        continue;
      }
      final childRelative =
          relativePath.isEmpty ? name : p.posix.join(relativePath, name);
      final child = await _copySafBooksDirectory(
        access,
        stagingRoot,
        relativePath: childRelative,
        onProgress: onProgress,
      );
      node.children.add(child);
    }
    node.finish();
    return node;
  }

  void _collectArchives({
    required _BooksFolderScanNode root,
    required List<String> bookPaths,
  }) {
    bookPaths.addAll(root.archivePaths);
    for (final child in root.children) {
      _collectArchives(root: child, bookPaths: bookPaths);
    }
  }

  void _collectImageBookPaths(
    _BooksFolderScanNode node,
    Directory stagingRoot,
    List<String> bookPaths, {
    required int depth,
  }) {
    final folder = _stagedDirectory(stagingRoot, node.relativePath);
    if (node.directImages) {
      bookPaths.add(folder.path);
      return;
    }
    if (node.hasImages &&
        !node.hasArchives &&
        depth >= 2 &&
        !_isImageContainerName(p.basename(node.relativePath))) {
      bookPaths.add(folder.path);
      return;
    }
    for (final child in node.children) {
      _collectImageBookPaths(child, stagingRoot, bookPaths, depth: depth + 1);
    }
  }

  File _stagedFile(Directory stagingRoot, String relativePath) =>
      File(p.joinAll([stagingRoot.path, ...relativePath.split('/')]));

  Directory _stagedDirectory(Directory stagingRoot, String relativePath) =>
      Directory(
        relativePath.isEmpty
            ? stagingRoot.path
            : p.joinAll([stagingRoot.path, ...relativePath.split('/')]),
      );

  bool _isBookArchive(String name) => const {
    '.epub',
    '.txt',
    '.mobi',
    '.prc',
    '.azw',
    '.azw3',
    '.kf8',
    '.pdf',
    '.zip',
    '.cbz',
    '.cbr',
    '.rar',
    '.cb7',
    '.7z',
    '.lzh',
    '.lha',
  }.contains(p.extension(name).toLowerCase());

  bool _isImageContainerName(String name) {
    final normalized = name.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
    return const {
      'img',
      'image',
      'images',
      'imagefolder',
      'imagefolders',
      'manga',
      'mangafolder',
      'comic',
      'comics',
      'comicsfolder',
      '画像',
      '画像フォルダ',
      '画像フォルダ一覧',
      '漫画',
      '漫画フォルダ',
      'マンガ',
      'マンガフォルダ',
    }.contains(normalized);
  }

  /// Pick image folders sequentially. Cancelling the native picker finishes
  /// the selection; each chosen folder is staged before opening the next one
  /// so iOS can safely replace its security-scoped folder grant.
  Future<void> _importImageFolders() async {
    final selectedFolderName = context.l10n.librarySelectedFolder;
    setState(() => _selectingFolders = true);
    Directory? stagingRoot;
    var folderIndex = 0;
    final stagedFolders = <String>[];

    try {
      final temporary = await getTemporaryDirectory();
      stagingRoot = Directory(
        p.join(
          temporary.path,
          'folders_import_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await stagingRoot.create(recursive: true);

      while (mounted) {
        AndroidSafDirectoryAccess? androidFolder;
        String? localFolderPath;
        String folderName;

        if (Platform.isAndroid) {
          androidFolder = await AndroidSafService.pickDirectory();
          if (androidFolder == null) break;
          folderName = _folderNameFromTreeId(
            androidFolder.treeDocumentId,
            fallback: selectedFolderName,
          );
        } else if (Platform.isIOS) {
          localFolderPath = await const MethodChannel(
            'mekuru/ios_files',
          ).invokeMethod<String>('pickFolder');
          if (localFolderPath == null) break;
          folderName = p.basename(p.normalize(localFolderPath));
          if (folderName.isEmpty || folderName == p.separator) {
            folderName = selectedFolderName;
          }
        } else if (Platform.isLinux) {
          localFolderPath = await FilePicker.getDirectoryPath();
          if (localFolderPath == null) break;
          folderName = p.basename(p.normalize(localFolderPath));
          if (folderName.isEmpty || folderName == p.separator) {
            folderName = selectedFolderName;
          }
        } else {
          break;
        }

        if (!mounted) break;
        final folderPath = p.join(
          stagingRoot.path,
          'folder_${folderIndex++}',
          folderName,
        );
        final stagedFolder = Directory(folderPath);
        await stagedFolder.create(recursive: true);

        final imageCount =
            Platform.isAndroid
                ? await _copySafFolder(androidFolder!, stagedFolder)
                : await _copyLocalFolder(localFolderPath!, stagedFolder);
        if (imageCount == 0) {
          await stagedFolder.delete(recursive: true);
          if (mounted) _showMessage(context.l10n.foldersNoImages);
          continue;
        }
        stagedFolders.add(stagedFolder.path);
      }

      if (stagedFolders.isNotEmpty && mounted) {
        await ref
            .read(bookImportProvider.notifier)
            .importFiles(stagedFolders, format: 'manga_folder');
      }
    } catch (error) {
      if (mounted) {
        _showMessage(context.l10n.libraryCouldNotReadFolder(details: '$error'));
      }
    } finally {
      if (stagingRoot != null) {
        try {
          if (await stagingRoot.exists()) {
            await stagingRoot.delete(recursive: true);
          }
        } catch (_) {
          // Temporary import staging is best-effort cleanup.
        }
      }
      if (mounted) setState(() => _selectingFolders = false);
    }
  }

  Future<int> _copyLocalFolder(String sourcePath, Directory destination) async {
    var imageCount = 0;
    final sourceDir = Directory(sourcePath);
    await for (final entity in sourceDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File || !_isFolderImportFile(entity.path)) continue;
      final relative = p.relative(entity.path, from: sourcePath);
      final target = File(p.join(destination.path, relative));
      await target.parent.create(recursive: true);
      await entity.copy(target.path);
      if (CbzParser.isImageFile(entity.path)) imageCount++;
    }
    return imageCount;
  }

  Future<int> _copySafFolder(
    AndroidSafDirectoryAccess access,
    Directory destination,
  ) async {
    var imageCount = 0;

    Future<void> copyDirectory(String relativePath) async {
      final names = await AndroidSafService.listNamesInTreeDir(
        access.treeUri,
        relativePath: relativePath,
      );
      final files = await AndroidSafService.listFilesInTreeDir(
        access.treeUri,
        relativePath,
      );
      final filesByName = {for (final file in files) file.name: file};

      for (final file in files) {
        if (!_isFolderImportFile(file.name)) continue;
        final bytes = await AndroidSafService.readBytesFromUri(file.uri);
        if (bytes == null) {
          throw FileSystemException('Could not read folder image', file.name);
        }
        final childPath =
            relativePath.isEmpty
                ? file.name
                : p.posix.join(relativePath, file.name);
        final target = File(
          p.joinAll([destination.path, ...childPath.split('/')]),
        );
        await target.parent.create(recursive: true);
        await target.writeAsBytes(bytes, flush: true);
        if (CbzParser.isImageFile(file.name)) imageCount++;
      }

      for (final name in names) {
        if (name.startsWith('.') || filesByName.containsKey(name)) continue;
        final childPath =
            relativePath.isEmpty ? name : p.posix.join(relativePath, name);
        await copyDirectory(childPath);
      }
    }

    await copyDirectory('');
    return imageCount;
  }

  bool _isFolderImportFile(String path) {
    final name = p.basename(path);
    return !name.startsWith('.') &&
        (CbzParser.isImageFile(name) ||
            p.extension(name).toLowerCase() == '.mokuro');
  }

  String _folderNameFromTreeId(String? documentId, {required String fallback}) {
    if (documentId == null || documentId.isEmpty) return fallback;
    final afterColon =
        documentId.contains(':') ? documentId.split(':').last : documentId;
    final normalized = afterColon.replaceAll('\\', '/');
    final base = p.posix.basename(normalized);
    return base.isEmpty ? fallback : base;
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

class _BooksFolderScanNode {
  _BooksFolderScanNode({required this.relativePath});

  final String relativePath;
  final List<_BooksFolderScanNode> children = [];
  final List<String> archivePaths = [];
  final List<String> documentPaths = [];
  bool directImages = false;
  bool directArchives = false;
  bool directDocuments = false;
  bool hasImages = false;
  bool hasArchives = false;
  bool hasDocuments = false;

  void finish() {
    hasImages = directImages || children.any((child) => child.hasImages);
    hasArchives = directArchives || children.any((child) => child.hasArchives);
    hasDocuments =
        directDocuments || children.any((child) => child.hasDocuments);
  }
}

class _FolderBrowserEntry {
  const _FolderBrowserEntry({
    required this.name,
    required this.isDirectory,
    this.safFile,
    this.localPath,
    this.size,
  });

  final String name;
  final bool isDirectory;
  final SafTreeFile? safFile;
  final String? localPath;
  final int? size;
}
