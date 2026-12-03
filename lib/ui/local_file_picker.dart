import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import 'widgets/focus_ring.dart';

class PickedLocalFile {
  const PickedLocalFile({
    required this.name,
    required this.path,
    required this.size,
    this.readBytes,
  });

  final String name;
  final String? path;
  final int? size;
  final Future<Uint8List> Function()? readBytes;

  Future<int?> length() async {
    final location = path;
    return location == null ? size : File(location).length();
  }

  Future<Uint8List> readAsBytes() {
    final location = path;
    if (location != null) return File(location).readAsBytes();
    final read = readBytes;
    if (read == null) throw const FileSystemException('无法读取本地文件');
    return read();
  }
}

Future<PickedLocalFile?> pickLocalFile(
  BuildContext context, {
  required String title,
  required List<String> extensions,
}) async {
  try {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (file == null) return null;
    return PickedLocalFile(
      name: file.name,
      path: file.path,
      size: await file.length(),
      readBytes: file.readAsBytes,
    );
  } on PlatformException catch (error) {
    if (error.code != 'explorer_not_found') rethrow;
    if (!await AppDevice.requestStorageRead()) {
      throw AppFailure(tr('需要允许访问存储权限才能浏览本地文件'));
    }
    if (!context.mounted) return null;
    final path = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (context) =>
            LocalFileBrowserPage(title: title, extensions: extensions),
      ),
    );
    if (path == null) return null;
    return PickedLocalFile(
      name: path.split(Platform.pathSeparator).last,
      size: await File(path).length(),
      path: path,
    );
  }
}

class LocalFileBrowserPage extends StatefulWidget {
  const LocalFileBrowserPage({
    super.key,
    required this.title,
    required this.extensions,
  });

  final String title;
  final List<String> extensions;

  @override
  State<LocalFileBrowserPage> createState() => _LocalFileBrowserPageState();
}

class _LocalFileBrowserPageState extends State<LocalFileBrowserPage> {
  late final Directory _root = _findRoot();
  late Directory _directory = _root;
  List<FileSystemEntity>? _entries;
  String? _error;
  bool _loading = true;

  static Directory _findRoot() {
    for (final path in [
      '/storage/emulated/0',
      '/sdcard',
      '/storage/self/primary',
    ]) {
      final directory = Directory(path);
      if (directory.existsSync()) return directory;
    }
    return Directory('/storage/emulated/0');
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await _directory.list(followLinks: false).toList();
      final allowed = widget.extensions
          .map((value) => value.toLowerCase())
          .toSet();
      final visible = entries.where((entity) {
        if (entity is Directory) return true;
        if (entity is! File) return false;
        final name = entity.path
            .split(Platform.pathSeparator)
            .last
            .toLowerCase();
        return allowed.any((suffix) => name.endsWith('.$suffix'));
      }).toList();
      visible.sort((a, b) {
        final aDirectory = a is Directory;
        final bDirectory = b is Directory;
        if (aDirectory != bDirectory) return aDirectory ? -1 : 1;
        return a.path.toLowerCase().compareTo(b.path.toLowerCase());
      });
      if (!mounted) return;
      setState(() {
        _entries = visible;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _open(FileSystemEntity entity) {
    if (entity is Directory) {
      setState(() => _directory = entity);
      _load();
    } else if (entity is File) {
      Navigator.pop(context, entity.path);
    }
  }

  void _goUp() {
    if (_directory.path == _root.path) return;
    setState(() => _directory = _directory.parent);
    _load();
  }

  void _handlePop(bool didPop, Object? result) {
    if (!didPop) _goUp();
  }

  @override
  Widget build(BuildContext context) {
    final atRoot = _directory.path == _root.path;
    return PopScope(
      canPop: atRoot,
      onPopInvokedWithResult: _handlePop,
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: atRoot ? tr('取消') : tr('上一级'),
            onPressed: atRoot ? Navigator.of(context).pop : _goUp,
            icon: Icon(atRoot ? Icons.close : Icons.arrow_back),
          ),
          title: Text(widget.title),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(30),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                _directory.path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        ),
        body: _body(atRoot),
      ),
    );
  }

  Widget _body(bool atRoot) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.folder_off_outlined, size: 40),
              const SizedBox(height: 12),
              Text(tr('无法读取目录：{0}', ['$_error']), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FocusRing(
                radius: 20,
                child: FilledButton(
                  autofocus: true,
                  onPressed: _load,
                  child: Text(tr('重试')),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final entries = _entries!;
    if (entries.isEmpty) {
      return Center(
        child: Text(
          atRoot
              ? tr('没有找到 {0} 文件', [widget.extensions.join(' / ')])
              : tr('当前目录没有可导入的文件'),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entity = entries[index];
        final directory = entity is Directory;
        final name = entity.path.split(Platform.pathSeparator).last;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: FocusRing(
            radius: 20,
            child: ListTile(
              autofocus: index == 0,
              leading: Icon(
                directory
                    ? Icons.folder_outlined
                    : Icons.insert_drive_file_outlined,
              ),
              title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: directory ? null : Text(tr('本地文件')),
              onTap: () => _open(entity),
            ),
          ),
        );
      },
    );
  }
}
