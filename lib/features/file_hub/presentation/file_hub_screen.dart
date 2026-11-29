import 'package:file_picker/file_picker.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../../core/database/app_database.dart';
import '../../live_tv/data/repositories/playlist_repository.dart';
import '../../local_media/presentation/local_media_player_screen.dart';
import 'file_hub_services.dart';
import '../../../core/widgets/orixon_logo_back_button.dart';

class FileHubScreen extends StatefulWidget {
  const FileHubScreen({super.key, this.database, this.initialShareFilePath, this.initialDirectoryPath, this.pickFileMode = false, this.onBack});
  final AppDatabase? database;
  final String? initialShareFilePath;
  final String? initialDirectoryPath;
  final bool pickFileMode;
  final VoidCallback? onBack;

  @override
  State<FileHubScreen> createState() => _FileHubScreenState();
}

enum _FileSection {
  explorer('Internal Storage', Icons.folder_open_rounded, Color(0xFF20C6B7)),
  downloads('Downloads', Icons.download_rounded, Color(0xFF34D399)),
  videos('Videos & Movies', Icons.movie_creation_outlined, Color(0xFFD552FF)),
  audio('Audio & Music', Icons.headphones_rounded, Color(0xFFF59E0B)),
  images('Pictures & Art', Icons.image_outlined, Color(0xFFEC4899)),
  apks('Apps (APK)', Icons.android_rounded, Color(0xFF10B981)),
  archives('ZIP & Playlists', Icons.folder_zip_outlined, Color(0xFF60A5FA)),
  shareHub('Universal Share Hub', Icons.hub_rounded, Color(0xFF20C6B7));

  const _FileSection(this.title, this.icon, this.color);
  final String title;
  final IconData icon;
  final Color color;
}

class _StorageVolumeInfo {
  const _StorageVolumeInfo({
    required this.name,
    required this.path,
    required this.totalBytes,
    required this.freeBytes,
  });
  final String name;
  final String path;
  final int totalBytes;
  final int freeBytes;
  int get usedBytes => (totalBytes - freeBytes).clamp(0, totalBytes);
  double get ratio => totalBytes > 0 ? (usedBytes / totalBytes).clamp(0.0, 1.0) : 0.35;
}

class _LanPeer {
  _LanPeer({required this.name, required this.ip, required this.httpPort});
  final String name;
  final String ip;
  final int httpPort;
}

class _FileHubScreenState extends State<FileHubScreen> {
  static const MethodChannel _sysChannel = MethodChannel('com.example.orixon/system_tools');
  static const Color _bg = Colors.transparent;
  static const Color _surface = Color(0xFF101A2A);
  static const Color _cyan = Color(0xFF20C6B7);
  static const Color _gold = Color(0xFFF59E0B);

  _FileSection _activeSection = _FileSection.explorer;
  String _currentPath = '/storage/emulated/0';
  String _searchQuery = '';
  bool _gridView = false;
  bool _showHidden = false;
  bool _hasAllFilesAccess = false;
  bool _isLoading = true;

  List<_StorageVolumeInfo> _volumes = [];
  List<FileSystemEntity> _entries = [];
  final Set<String> _selectedPaths = {};
  final List<String> _clipboardPaths = [];
  bool _clipboardIsCut = false;

  HttpServer? _httpShareServer;
  RawDatagramSocket? _lanRadarSocket;
  Timer? _lanBroadcastTimer;
  String _localIp = '127.0.0.1';
  final int _httpPort = 8888;
  bool _httpShareRunning = false;
  bool _shareHubEnabled = true;
  Timer? _shareAutoStopTimer;
  String? _httpShareToken;
  bool _lanRadarRunning = false;
  final Map<String, _LanPeer> _lanPeers = {};
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.initialShareFilePath != null &&
        widget.initialShareFilePath!.trim().isNotEmpty) {
      _activeSection = _FileSection.shareHub;
      _selectedPaths.add(widget.initialShareFilePath!.trim());
    }
    if (widget.initialDirectoryPath != null &&
        widget.initialDirectoryPath!.trim().isNotEmpty) {
      final dir = Directory(widget.initialDirectoryPath!.trim());
      if (!dir.existsSync()) {
        try {
          dir.createSync(recursive: true);
        } catch (_) {}
      }
      _activeSection = _FileSection.explorer;
      _currentPath = dir.path;
    }
    _initFileHub();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _lanBroadcastTimer?.cancel();
    _lanRadarSocket?.close();
    _httpShareServer?.close(force: true);
    _shareAutoStopTimer?.cancel();
    super.dispose();
  }

  List<_FileSection> get _visibleSections => _FileSection.values.where((section) {
    if (section == _FileSection.videos ||
        section == _FileSection.audio ||
        section == _FileSection.images) {
      return false;
    }
    if (section == _FileSection.shareHub) return _shareHubEnabled;
    return true;
  }).toList(growable: false);

  void _handleFileHubBack() {
    if (_selectedPaths.isNotEmpty) {
      setState(_selectedPaths.clear);
      return;
    }
    if (_activeSection != _FileSection.explorer) {
      setState(() => _activeSection = _FileSection.explorer);
      _loadEntries();
      return;
    }
    final volume = _volumes
        .where((item) =>
            p.equals(p.normalize(item.path), p.normalize(_currentPath)) ||
            p.isWithin(item.path, _currentPath))
        .fold<_StorageVolumeInfo?>(
          null,
          (best, item) => best == null || item.path.length > best.path.length
              ? item
              : best,
        );
    final rootPath = volume?.path ?? (_volumes.isNotEmpty ? _volumes.first.path : _currentPath);
    final parent = p.dirname(_currentPath);
    if (!p.equals(p.normalize(_currentPath), p.normalize(rootPath)) &&
        (p.equals(p.normalize(parent), p.normalize(rootPath)) ||
            p.isWithin(rootPath, parent)) &&
        Directory(parent).existsSync()) {
      setState(() => _currentPath = parent);
      _loadEntries();
      return;
    }
    final onBack = widget.onBack;
    if (onBack != null) {
      onBack();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _initFileHub() async {
    setState(() => _isLoading = true);
    await _detectLocalIp();
    await _checkStorageAccessAndVolumes();
    await _loadSavedSettings();
    await _loadEntries();
  }

  Future<void> _loadSavedSettings() async {
    final db = widget.database;
    if (db == null) return;
    try {
      final rows = await db.select(db.appSettings).get();
      for (final r in rows) {
        if (r.key == 'System & Advanced::Share Hub module') {
          _shareHubEnabled = r.value != 'false';
        } else if (r.key.endsWith('Show hidden files')) {
          _showHidden = r.value == 'true';
        }
      }
      if (!_shareHubEnabled && _activeSection == _FileSection.shareHub) {
        _activeSection = _FileSection.explorer;
        _selectedPaths.clear();
      }
    } catch (_) {}
  }

  Future<void> _detectLocalIp() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback &&
              (addr.address.startsWith('192.168.') ||
                  addr.address.startsWith('10.') ||
                  addr.address.startsWith('172.'))) {
            _localIp = addr.address;
            return;
          }
        }
      }
    } catch (_) {}
    if (Platform.isAndroid) {
      try {
        _localIp = await _sysChannel.invokeMethod<String>('getLocalWifiIp') ??
            '127.0.0.1';
      } catch (_) {}
    }
  }

  Future<void> _openHotspotSettings() async {
    if (!Platform.isAndroid) {
      _showSnack('Hotspot settings are available on Android devices.');
      return;
    }
    try {
      await _sysChannel.invokeMethod('openHotspotSettings');
    } catch (error) {
      _showSnack('Could not open hotspot settings: $error');
    }
  }

  Future<void> _checkStorageAccessAndVolumes() async {
    if (Platform.isAndroid) {
      try {
        _hasAllFilesAccess = await _sysChannel.invokeMethod<bool>('hasAllFilesPermission') ?? false;
        final rawVols = await _sysChannel.invokeMethod<List<dynamic>>('getStorageRoots');
        if (rawVols != null && rawVols.isNotEmpty) {
          _volumes = rawVols.map((item) {
            final m = Map<String, dynamic>.from(item as Map);
            return _StorageVolumeInfo(
              name: (m['name'] ?? 'Storage').toString(),
              path: (m['path'] ?? '/storage/emulated/0').toString(),
              totalBytes: (m['totalBytes'] as num?)?.toInt() ?? 0,
              freeBytes: (m['freeBytes'] as num?)?.toInt() ?? 0,
            );
          }).toList();
        }
      } catch (_) {}
    }
    if (_volumes.isEmpty) {
      final p0 = Directory('/storage/emulated/0').existsSync()
          ? '/storage/emulated/0'
          : Directory.current.path;
      var totalBytes = 0;
      var freeBytes = 0;
      if (Platform.isAndroid) {
        try {
          final stats = await _sysChannel.invokeMethod<Map<dynamic, dynamic>>(
            'getRealStorageStats',
          );
          totalBytes = (stats?['totalBytes'] as num?)?.toInt() ?? 0;
          freeBytes = (stats?['availableBytes'] as num?)?.toInt() ?? 0;
        } catch (_) {}
      }
      _volumes = [
        _StorageVolumeInfo(
          name: 'Internal Storage',
          path: p0,
          totalBytes: totalBytes,
          freeBytes: freeBytes,
        ),
      ];
    }
    if (!Directory(_currentPath).existsSync()) _currentPath = _volumes.first.path;
  }

  Future<void> _chooseAccessibleFolder() async {
    try {
      final selectedPath = await FilePicker.getDirectoryPath(
        dialogTitle: 'Choose a folder for ORIXON File Hub',
        initialDirectory: Directory(_currentPath).existsSync()
            ? _currentPath
            : Directory.current.path,
      );
      if (selectedPath == null || !mounted) return;
      final selectedDirectory = Directory(selectedPath);
      if (!await selectedDirectory.exists()) {
        _showSnack('The selected folder is no longer available.');
        return;
      }
      setState(() {
        _currentPath = selectedDirectory.path;
        _volumes = [
          _StorageVolumeInfo(
            name: p.basename(selectedDirectory.path).isEmpty
                ? selectedDirectory.path
                : p.basename(selectedDirectory.path),
            path: selectedDirectory.path,
            totalBytes: 0,
            freeBytes: 0,
          ),
        ];
        _activeSection = _FileSection.explorer;
        _selectedPaths.clear();
      });
      await _loadEntries();
    } catch (error) {
      _showSnack('Could not open the selected folder: $error');
    }
  }

  Future<void> _requestFullStoragePermission() async {
    if (!Platform.isAndroid) return;
    try {
      await _sysChannel.invokeMethod<bool>(
        'requestModulePermission',
        {'module': 'file'},
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await _checkStorageAccessAndVolumes();
      await _loadEntries();
    } catch (_) {}
  }

  Future<void> _loadEntries() async {
    await _loadSavedSettings();
    if (!mounted || _activeSection == _FileSection.shareHub) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    setState(() => _isLoading = true);
    final results = <FileSystemEntity>[];
    try {
      if (_activeSection == _FileSection.explorer) {
        final d = Directory(_currentPath);
        if (d.existsSync()) {
          results.addAll(
            d.listSync(followLinks: false).where(
                  (e) => _showHidden || !p.basename(e.path).startsWith('.'),
                ),
          );
        }
      } else if (_activeSection == _FileSection.downloads) {
        final dl = Directory(p.join(_volumes.first.path, 'Download'));
        if (dl.existsSync()) {
          results.addAll(
            dl.listSync(followLinks: false).where(
                  (e) => _showHidden || !p.basename(e.path).startsWith('.'),
                ),
          );
        }
      } else {
        final root = _volumes.first.path;
        final scanDirs = <Directory>[
          for (final sub in ['Download', 'Movies', 'Video', 'DCIM', 'Pictures', 'Music', 'Documents', 'Bluetooth'])
            Directory(p.join(root, sub)),
        ];
        if (_showHidden && Directory(root).existsSync()) {
          for (final ent in Directory(root).listSync(followLinks: false)) {
            if (ent is Directory && p.basename(ent.path).startsWith('.')) {
              scanDirs.add(ent);
            }
          }
        }
        for (final d in scanDirs) {
          if (d.existsSync()) _collectFiles(d, results, 0, 3);
        }
      }
    } catch (_) {}

    final q = _searchQuery.trim().toLowerCase();
    final filtered = results.where((e) => q.isEmpty || p.basename(e.path).toLowerCase().contains(q)).toList();
    filtered.sort((a, b) {
      final aDir = a is Directory;
      final bDir = b is Directory;
      if (aDir != bDir) return aDir ? -1 : 1;
      return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
    });
    if (mounted) setState(() { _entries = filtered; _isLoading = false; });
  }

  void _collectFiles(Directory dir, List<FileSystemEntity> out, int depth, int maxD) {
    if (depth > maxD || out.length >= 500) return;
    try {
      for (final ent in dir.listSync(followLinks: false)) {
        if (!_showHidden && p.basename(ent.path).startsWith('.')) continue;
        if (ent is File && _matchesSection(ent.path, _activeSection)) {
          out.add(ent);
        } else if (ent is Directory && depth < maxD) {
          _collectFiles(ent, out, depth + 1, maxD);
        }
      }
    } catch (_) {}
  }

  bool _matchesSection(String path, _FileSection sec) {
    final ext = p.extension(path).toLowerCase();
    switch (sec) {
      case _FileSection.videos: return const {'.mp4', '.mkv', '.avi', '.mov', '.webm', '.ts', '.flv', '.m4v'}.contains(ext);
      case _FileSection.audio: return const {'.mp3', '.aac', '.wav', '.flac', '.ogg', '.m4a'}.contains(ext);
      case _FileSection.images: return const {'.jpg', '.jpeg', '.png', '.webp', '.gif'}.contains(ext);
      case _FileSection.apks: return ext == '.apk' || ext == '.apks' || ext == '.xapk';
      case _FileSection.archives: return const {'.zip', '.tar', '.gz', '.m3u', '.m3u8'}.contains(ext);
      default: return true;
    }
  }

  int _safeSize(File f) { try { return f.lengthSync(); } catch (_) { return 0; } }

  String _formatBytes(int b) {
    if (b <= 0) return '0 B';
    const u = ['B', 'KB', 'MB', 'GB', 'TB'];
    var v = b.toDouble();
    var i = 0;
    while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
    return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${u[i]}';
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
  }

  MediaFile _toMediaFile(String filePath, String displayTitle) {
    return MediaFile(
      id: 0,
      filePath: filePath,
      fileName: displayTitle,
      folderName: 'File Hub',
      sizeBytes: 0,
      durationMs: 0,
      lastPositionMs: 0,
      isFavorite: false,
      lastPlayedAt: null,
      dateAdded: DateTime.now(),
      preferredAudioTrack: null,
      preferredSubtitleTrack: null,
    );
  }

  Future<void> _onTapEntity(FileSystemEntity entity) async {
    if (widget.pickFileMode && entity is File) {
      Navigator.of(context).pop(entity.path);
      return;
    }
    if (_selectedPaths.isNotEmpty) {
      setState(() => _selectedPaths.contains(entity.path) ? _selectedPaths.remove(entity.path) : _selectedPaths.add(entity.path));
      return;
    }
    if (entity is Directory) {
      setState(() { _activeSection = _FileSection.explorer; _currentPath = entity.path; });
      await _loadEntries();
      return;
    }
    if (entity is File) {
      final ext = p.extension(entity.path).toLowerCase();
      if (_matchesSection(entity.path, _FileSection.videos)) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => LocalMediaPlayerScreen(video: _toMediaFile(entity.path, p.basename(entity.path)))),
        );
        return;
      }
      if (ext == '.zip') {
        await _showZipExtractionOptions(entity);
        return;
      }
      if (const {
        '.txt', '.json', '.srt', '.vtt', '.m3u', '.m3u8', '.log', '.csv',
      }.contains(ext)) {
        if (ext == '.m3u' || ext == '.m3u8') {
          await _importM3uToLiveTv(entity);
        } else {
          await _showTextFile(entity);
        }
        return;
      }
      if (Platform.isAndroid) {
        await _sysChannel.invokeMethod('openFileExternal', {'path': entity.path, 'mimeType': ext == '.apk' ? 'application/vnd.android.package-archive' : '*/*'});
      }
    }
  }

  Future<void> _showZipExtractionOptions(File zipFile) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _surface,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Extract Archive',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_rounded, color: _cyan),
              title: const Text('Extract Here'),
              subtitle: const Text('Use the current folder'),
              onTap: () => Navigator.pop(context, 'here'),
            ),
            ListTile(
              leading: const Icon(Icons.create_new_folder_rounded, color: _cyan),
              title: const Text('Extract to New Folder'),
              subtitle: const Text('Create a folder named after the archive'),
              onTap: () => Navigator.pop(context, 'new'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_rounded, color: _cyan),
              title: const Text('Choose Destination'),
              subtitle: const Text('Select another destination folder'),
              onTap: () => Navigator.pop(context, 'choose'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;

    Directory? target;
    if (choice == 'here') {
      target = Directory(p.dirname(zipFile.path));
    } else if (choice == 'new') {
      target = Directory(
        p.join(p.dirname(zipFile.path), p.basenameWithoutExtension(zipFile.path)),
      );
    } else {
      final path = await FilePicker.getDirectoryPath(
        dialogTitle: 'Choose ZIP extraction destination',
      );
      if (path != null) target = Directory(path);
    }
    if (target == null || !mounted) return;
    await _extractZipWithProgress(zipFile, target);
  }

  Future<void> _extractZipWithProgress(File zipFile, Directory target) async {
    final progress = ValueNotifier<double>(0);
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _surface,
        title: const Text('Extracting Archive'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: value == 0 ? null : value),
              const SizedBox(height: 10),
              Text('${(value * 100).round()}%'),
              const SizedBox(height: 6),
              Text(
                target.path,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    try {
      final count = await PureDartZipEngine.extractZip(
        zipFile,
        target,
        onProgress: (current, total) {
          if (total > 0) progress.value = current / total;
        },
      );
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      await dialog;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Extracted $count files.'),
            action: SnackBarAction(
              label: 'OPEN FOLDER',
              onPressed: () {
                setState(() {
                  _activeSection = _FileSection.explorer;
                  _currentPath = target.path;
                });
                _loadEntries();
              },
            ),
          ),
        );
        await _loadEntries();
      }
    } catch (error) {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      await dialog;
      if (mounted) _showSnack('ZIP extract error: $error');
    } finally {
      progress.dispose();
    }
  }

  Future<void> _importM3uToLiveTv(File m3uFile) async {
    final db = widget.database;
    if (db == null) return;
    try {
      var content = await m3uFile.readAsString();
      final name = p.basenameWithoutExtension(m3uFile.path);
      if (!content.contains('#EXTINF:')) {
        content = '#EXTM3U\n#EXTINF:-1 group-title="Live TV",$name\n${m3uFile.path}\n';
      }
      final playlistRepo = PlaylistRepository(database: db);
      final created = await playlistRepo.createPlaylist(name: name, sourceUrlOrPath: m3uFile.path);
      final res = await playlistRepo.importM3u(playlistId: created.id, content: content);
      _showSnack('Imported ${res.inserted} channels from $name into Live TV!');
    } catch (e) { _showSnack('Import error: $e'); }
  }

  Future<void> _createZipFromSelected() async {
    if (_selectedPaths.isEmpty) return;
    final outFile = File(p.join(_currentPath, 'orixon_archive_${DateTime.now().millisecondsSinceEpoch ~/ 1000}.zip'));
    try {
      final added = await PureDartZipEngine.createZip(_selectedPaths.toList(), outFile);
      setState(() => _selectedPaths.clear());
      _showSnack('Created ${p.basename(outFile.path)} ($added files)');
      await _loadEntries();
    } catch (e) { _showSnack('ZIP error: $e'); }
  }

  Future<void> _pasteClipboardHere() async {
    if (_clipboardPaths.isEmpty) return;
    int count = 0;
    for (final src in _clipboardPaths) {
      final dest = p.join(_currentPath, p.basename(src));
      if (src == dest) continue;
      try {
        if (FileSystemEntity.isFileSync(src)) {
          File(src).copySync(dest);
          if (_clipboardIsCut) File(src).deleteSync();
          count++;
        }
      } catch (_) {}
    }
    setState(() { _clipboardPaths.clear(); _clipboardIsCut = false; _selectedPaths.clear(); });
    _showSnack('Pasted $count item(s)');
    await _loadEntries();
  }

  Future<void> _deleteSelected() async {
    for (final path in _selectedPaths) {
      try {
        if (FileSystemEntity.isDirectorySync(path)) {
          Directory(path).deleteSync(recursive: true);
        } else {
          File(path).deleteSync();
        }
      } catch (_) {}
    }
    setState(() => _selectedPaths.clear());
    await _loadEntries();
  }

  Future<void> _createNewFolder() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _surface,
        title: const Text('New Folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Folder name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('CANCEL')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('CREATE'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    if (name.contains('/') || name.contains('\\') || name == '.' || name == '..') {
      _showSnack('Invalid folder name.');
      return;
    }
    try {
      final folder = Directory(p.join(_currentPath, name));
      if (await folder.exists()) {
        _showSnack('A folder with that name already exists.');
        return;
      }
      await folder.create();
      await _loadEntries();
      _showSnack('Folder created.');
    } catch (error) {
      _showSnack('Could not create folder: $error');
    }
  }

  Future<bool> _filesHaveSameContent(File first, File second) async {
    try {
      final firstLength = await first.length();
      if (firstLength != await second.length() || firstLength > 64 * 1024 * 1024) {
        return false;
      }
      final aa = await first.readAsBytes();
      final bb = await second.readAsBytes();
      if (aa.length != bb.length) return false;
      for (var i = 0; i < aa.length; i++) {
        if (aa[i] != bb[i]) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _findDuplicateFiles() async {
    final root = Directory(_currentPath);
    if (!await root.exists()) return;
    _showSnack('Scanning current folder for duplicate files...');
    final bySize = <int, List<File>>{};
    var scanned = 0;
    try {
      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File ||
            FileSystemEntity.typeSync(entity.path, followLinks: false) !=
                FileSystemEntityType.file) {
          continue;
        }
        scanned++;
        if (scanned > 5000) break;
        final size = await entity.length();
        if (size > 0 && size <= 64 * 1024 * 1024) {
          bySize.putIfAbsent(size, () => []).add(entity);
        }
      }
      final groups = <List<File>>[];
      for (final files in bySize.values.where((items) => items.length > 1)) {
        final remaining = [...files];
        while (remaining.length > 1) {
          final first = remaining.removeAt(0);
          final duplicates = <File>[first];
          for (final candidate in [...remaining]) {
            if (await _filesHaveSameContent(first, candidate)) {
              duplicates.add(candidate);
              remaining.remove(candidate);
            }
          }
          if (duplicates.length > 1) groups.add(duplicates);
        }
      }
      if (!mounted) return;
      final groupSizes = <int>[];
      for (final group in groups) {
        groupSizes.add(await group.first.length());
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: _surface,
          title: const Text('Duplicate Files'),
          content: SizedBox(
            width: 480,
            height: 420,
            child: groups.isEmpty
                ? const Center(child: Text('No identical files found in this folder.'))
                : ListView(
                    children: [
                      for (var i = 0; i < groups.length; i++) ...[
                        Text(
                          'Group ${i + 1} • ${_formatBytes(groupSizes[i])}',
                          style: const TextStyle(color: _cyan, fontWeight: FontWeight.w800),
                        ),
                        for (final file in groups[i])
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.insert_drive_file_outlined),
                            title: Text(p.basename(file.path), maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(file.path, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                    ],
                  ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('CLOSE')),
          ],
        ),
      );
    } catch (error) {
      _showSnack('Duplicate scan failed: $error');
    }
  }

  Future<void> _showTextFile(File file) async {
    try {
      if (await file.length() > 2 * 1024 * 1024) {
        _showSnack('Text preview is limited to 2 MB.');
        return;
      }
      final content = await file.readAsString();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: _surface,
          title: Text(p.basename(file.path), maxLines: 1, overflow: TextOverflow.ellipsis),
          content: SizedBox(
            width: 620,
            height: 520,
            child: SingleChildScrollView(
              child: SelectableText(
                content,
                style: const TextStyle(color: Colors.white70, fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('CLOSE')),
          ],
        ),
      );
    } catch (error) {
      _showSnack('Could not open text file: $error');
    }
  }

  Future<void> _cleanJunkFiles() async {
    int count = 0;
    try {
      for (final dName in ['Download', 'Movies', 'DCIM']) {
        final d = Directory(p.join(_volumes.first.path, dName));
        if (!d.existsSync()) continue;
        for (final ent in d.listSync(recursive: true, followLinks: false)) {
          if (ent is File && const {'.tmp', '.temp', '.log', '.bak', '.old'}.contains(p.extension(ent.path).toLowerCase())) {
            try { ent.deleteSync(); count++; } catch (_) {}
          }
        }
      }
    } catch (_) {}
    _showSnack('Cleaned $count junk files!');
    await _loadEntries();
  }

    Future<void> _shareViaGlobalCloudLink(List<String> currentSelected) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF080D18),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFF20C6B7)),
        ),
        title: const Row(
          children: [
            Icon(Icons.public_rounded, color: Color(0xFF20C6B7)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Cloud Relay (Send & Receive)',
                style: TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFF20C6B7)),
              ),
              tileColor: const Color(0xFF20C6B7).withValues(alpha: 0.12),
              leading: const Icon(Icons.cloud_upload_rounded, color: Color(0xFF20C6B7), size: 26),
              title: const Text(
                'Send File (Create Share Code & Link)',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13.5),
              ),
              subtitle: const Text(
                'Upload any file to get a 6-digit code & browser download link',
                style: TextStyle(color: Colors.white60, fontSize: 11.5),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _performCloudUpload(currentSelected);
              },
            ),
            const SizedBox(height: 10),
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFFA855F7)),
              ),
              tileColor: const Color(0xFFA855F7).withValues(alpha: 0.12),
              leading: const Icon(Icons.cloud_download_rounded, color: Color(0xFFA855F7), size: 26),
              title: const Text(
                'Receive File (Enter Code or Link)',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13.5),
              ),
              subtitle: const Text(
                'Enter 6-digit share code or paste link to download into Orixon',
                style: TextStyle(color: Colors.white60, fontSize: 11.5),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _receiveFileFromLinkDialog();
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _performCloudUpload(List<String> currentSelected) async {
    String? filePath = currentSelected.isNotEmpty ? currentSelected.first : null;
    if (filePath == null || !File(filePath).existsSync()) {
      try {
        final picked = await FilePicker.pickFiles();
        if (picked.isNotEmpty && picked.first.path != null) {
          filePath = picked.first.path!;
        }
      } catch (_) {}
    }
    if (filePath == null || !File(filePath).existsSync()) {
      _showSnack('No file selected.');
      return;
    }

    const maxCloudUploadBytes = 100 * 1024 * 1024;
    final file = File(filePath);
    final fileLength = await file.length();
    if (fileLength <= 0 || fileLength > maxCloudUploadBytes) {
      _showSnack('Cloud sharing supports files up to 100 MB.');
      return;
    }

    final rawName = p.basename(filePath)
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    // A six-digit timestamp is guessable. Use a 192-bit random share token.
    final shareCode = _newShareToken();
    final binId = 'orx$shareCode';
    final targetUri = Uri.https('filebin.net', '/$binId/$rawName');

    _showSnack('Uploading $rawName to external relay...');
    String? shareUrl;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    try {
      final req = await client.postUrl(targetUri);
      req.headers.set('User-Agent', 'Orixon/1.0');
      req.headers.set('cid', binId);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.contentLength = fileLength;
      await req.addStream(file.openRead());
      final resp = await req.close().timeout(const Duration(minutes: 3));
      await resp.drain<void>();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        shareUrl = targetUri.toString();
      } else {
        throw HttpException('Cloud relay returned HTTP ${resp.statusCode}.');
      }
    } catch (e) {
      _showSnack('Cloud upload failed. Use Wi-Fi Share for local transfer. ($e)');
      return;
    } finally {
      client.close(force: true);
    }

    if (!mounted) return;
    final completedShareUrl = shareUrl;
    await Clipboard.setData(ClipboardData(text: completedShareUrl));
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF080D18),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFF20C6B7)),
        ),
        title: const Row(
          children: [
            Icon(Icons.check_circle_rounded, color: Color(0xFF20C6B7)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Share Link & Receive Code Ready',
                style: TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
              decoration: BoxDecoration(
                color: const Color(0xFF20C6B7).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF20C6B7)),
              ),
              child: Column(
                children: [
                  const Text(
                    'SECURE RECEIVE CODE (KEEP PRIVATE)',
                    style: TextStyle(color: Colors.white70, fontSize: 10.5, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    '$shareCode|$rawName',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Direct Browser Link (Copied to Clipboard):',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF050B16),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white24),
              ),
              child: SelectableText(
                completedShareUrl,
                style: const TextStyle(
                  color: Color(0xFF20C6B7),
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('CLOSE'),
          ),
        ],
      ),
    );
  }

  Future<void> _receiveFileFromLinkDialog() async {
    final ctrl = TextEditingController();
    if (!mounted) return;
    final rawInput = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF080D18),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFF20C6B7)),
        ),
        title: const Text(
          'Receive File (Enter Secure Code or Link)',
          style: TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w800),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'Paste external HTTPS share link or secure code|filename',
            labelText: 'Share Link or Secure Code',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('RECEIVE FILE'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (rawInput == null || rawInput.isEmpty) return;

    var url = rawInput;
    if (!url.startsWith('http') && url.contains('|')) {
      final parts = url.split('|');
      final token = parts.first.trim().replaceFirst(RegExp(r'^ORX-', caseSensitive: false), '');
      final fileName = p.basename(parts.last.trim());
      if (!RegExp(r'^[a-fA-F0-9]{48}$').hasMatch(token) ||
          fileName.isEmpty || fileName == '.' || fileName == '..') {
        _showSnack('Invalid secure share code.');
        return;
      }
      url = Uri.https('filebin.net', '/orx$token/$fileName').toString();
    }

    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'filebin.net' ||
        uri.userInfo.isNotEmpty ||
        uri.pathSegments.length != 2 ||
        !RegExp(r'^orx[a-fA-F0-9]{48}$').hasMatch(uri.pathSegments.first)) {
      _showSnack('Only valid external HTTPS share links are supported.');
      return;
    }

    final rawName = uri.pathSegments.last;
    final name = p.basename(rawName)
        .replaceAll(RegExp(r'[\\\\/:*?"<>|]'), '_')
        .trim();
    if (name.isEmpty || name == '.' || name == '..') {
      _showSnack('Invalid file name in share link.');
      return;
    }

    _showSnack('Receiving file...');
    const maxReceivedBytes = 100 * 1024 * 1024;
    final saveDir = Directory(
      Platform.isAndroid
          ? '/storage/emulated/0/Download'
          : '${Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.current.path}/Downloads',
    );
    try {
      if (!saveDir.existsSync()) await saveDir.create(recursive: true);
      var savePath = p.join(saveDir.path, name);
      var suffix = 1;
      while (FileSystemEntity.typeSync(savePath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        final ext = p.extension(name);
        final stem = p.basenameWithoutExtension(name);
        savePath = p.join(saveDir.path, '$stem ($suffix)$ext');
        suffix++;
      }

      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      File? outputFile;
      IOSink? sink;
      var completed = false;
      try {
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        req.headers.set('User-Agent', 'Orixon/1.0');
        final resp = await req.close().timeout(const Duration(minutes: 3));
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          await resp.drain<void>();
          throw HttpException('Share server returned HTTP ${resp.statusCode}.');
        }
        if (resp.contentLength > maxReceivedBytes) {
          await resp.drain<void>();
          throw const FormatException('Received file exceeds the 100 MB safety limit.');
        }

        outputFile = File(savePath);
        await outputFile.create(exclusive: true);
        sink = outputFile.openWrite(mode: FileMode.writeOnly);
        var received = 0;
        await for (final chunk in resp) {
          received += chunk.length;
          if (received > maxReceivedBytes) {
            throw const FormatException('Received file exceeds the 100 MB safety limit.');
          }
          sink.add(chunk);
        }
        await sink.flush();
        await sink.close();
        sink = null;
        completed = true;
      } finally {
        try { await sink?.close(); } catch (_) {}
        client.close(force: true);
        if (!completed && outputFile != null) {
          try { await outputFile.delete(); } catch (_) {}
        }
      }

      _showSnack('Received & saved to $savePath');
      await _loadEntries();
    } catch (e) {
      _showSnack('Receive failed: $e');
    }
  }

  Future<void> _shareNative(List<String> paths) async {
    if (paths.isEmpty) { _showSnack('Select files first to share via Orixon Share.'); return; }
    if (Platform.isAndroid) {
      await _sysChannel.invokeMethod('shareFileExternal', {'paths': paths});
    }
  }

  String _newShareToken() {
    final random = math.Random.secure();
    return List<int>.generate(24, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  String _htmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  Future<void> _toggleHttpShare(bool enable) async {
    if (!enable) {
      _shareAutoStopTimer?.cancel();
      _shareAutoStopTimer = null;
      await _httpShareServer?.close(force: true);
      _httpShareServer = null;
      _httpShareToken = null;
      if (_lanRadarRunning) await _toggleLanRadar(false);
      if (mounted) setState(() => _httpShareRunning = false);
      return;
    }
    try {
      if (Platform.isAndroid) {
        final granted = await _sysChannel.invokeMethod<bool>(
          'requestModulePermission',
          {'module': 'share'},
        );
        if (granted != true) {
          _showSnack('Nearby-device permission is required to start Share Hub.');
          return;
        }
      }
      await _detectLocalIp();
      final token = _newShareToken();
      final server = await HttpServer.bind(InternetAddress.anyIPv4, _httpPort, shared: true);
      _httpShareToken = token;
      _httpShareServer = server;
      server.listen((req) async {
        try {
          if (req.uri.queryParameters['token'] != token) {
            req.response.statusCode = HttpStatus.unauthorized;
            req.response.write('Unauthorized');
            await req.response.close();
            return;
          }

          if (req.method == 'GET' && req.uri.path == '/download') {
            final requested = req.uri.queryParameters['path'];
            if (requested == null || requested.isEmpty) {
              req.response.statusCode = HttpStatus.badRequest;
              await req.response.close();
              return;
            }
            final root = Directory(_currentPath);
            if (!root.existsSync()) {
              req.response.statusCode = HttpStatus.notFound;
              await req.response.close();
              return;
            }
            final rootPath = await root.resolveSymbolicLinks();
            final file = File(requested);
            if (!file.existsSync() ||
                await FileSystemEntity.type(file.path, followLinks: false) !=
                    FileSystemEntityType.file) {
              req.response.statusCode = HttpStatus.notFound;
              await req.response.close();
              return;
            }
            final resolvedFile = await file.resolveSymbolicLinks();
            if (p.dirname(resolvedFile) != rootPath) {
              req.response.statusCode = HttpStatus.forbidden;
              await req.response.close();
              return;
            }
            final sharedFile = File(resolvedFile);
            final fileLength = await sharedFile.length();
            var startByte = 0;
            var endByte = fileLength - 1;
            var responseStatus = HttpStatus.ok;
            final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
            if (rangeHeader != null) {
              final normalizedRange = rangeHeader.trim();
              final match = RegExp(r'^bytes=([0-9]*)-([0-9]*)')
                  .firstMatch(normalizedRange);
              if (match == null ||
                  match.end != normalizedRange.length ||
                  fileLength == 0) {
                req.response.statusCode =
                    HttpStatus.requestedRangeNotSatisfiable;
                req.response.headers.set(
                  HttpHeaders.contentRangeHeader,
                  'bytes */$fileLength',
                );
                await req.response.close();
                return;
              }
              final first = match.group(1) ?? '';
              final last = match.group(2) ?? '';
              if (first.isEmpty) {
                final suffixLength = int.tryParse(last);
                if (suffixLength == null || suffixLength <= 0) {
                  req.response.statusCode =
                      HttpStatus.requestedRangeNotSatisfiable;
                  req.response.headers.set(
                    HttpHeaders.contentRangeHeader,
                    'bytes */$fileLength',
                  );
                  await req.response.close();
                  return;
                }
                startByte =
                    (fileLength - suffixLength).clamp(0, fileLength).toInt();
              } else {
                startByte = int.tryParse(first) ?? fileLength;
                endByte =
                    last.isEmpty ? fileLength - 1 : (int.tryParse(last) ?? -1);
              }
              if (startByte >= fileLength || endByte < startByte) {
                req.response.statusCode =
                    HttpStatus.requestedRangeNotSatisfiable;
                req.response.headers.set(
                  HttpHeaders.contentRangeHeader,
                  'bytes */$fileLength',
                );
                await req.response.close();
                return;
              }
              endByte = endByte.clamp(0, fileLength - 1).toInt();
              responseStatus = HttpStatus.partialContent;
            }
            req.response.statusCode = responseStatus;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              (endByte - startByte + 1).toString(),
            );
            if (responseStatus == HttpStatus.partialContent) {
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $startByte-$endByte/$fileLength',
              );
            }
            final extension = p.extension(resolvedFile).toLowerCase();
            final mimeType = switch (extension) {
              '.mp4' || '.m4v' => 'video/mp4',
              '.mkv' => 'video/x-matroska',
              '.webm' => 'video/webm',
              '.mov' => 'video/quicktime',
              '.mp3' => 'audio/mpeg',
              '.m4a' => 'audio/mp4',
              '.aac' => 'audio/aac',
              '.flac' => 'audio/flac',
              _ => 'application/octet-stream',
            };
            req.response.headers.set(HttpHeaders.contentTypeHeader, mimeType);
            req.response.headers.set(
              'content-disposition',
              'attachment; filename="${Uri.encodeComponent(p.basename(resolvedFile))}"',
            );
            req.response.headers.set('x-content-type-options', 'nosniff');
            await req.response.addStream(
              sharedFile.openRead(startByte, endByte + 1),
            );
            await req.response.close();
            return;
          }

          if (req.method == 'POST' && req.uri.path == '/upload') {
            // Stream uploads directly to disk; permit large files without buffering in RAM.
            const maxUploadBytes = 8 * 1024 * 1024 * 1024;
            final rawName = req.uri.queryParameters['name'] ?? 'upload.bin';
            final safeName = p.basename(rawName).replaceAll(RegExp(r'[\\\\/:*?"<>|]'), '_');
            if (safeName.isEmpty || safeName == '.' || safeName == '..') {
              req.response.statusCode = HttpStatus.badRequest;
              await req.response.close();
              return;
            }
            final base = _volumes.isNotEmpty
                ? _volumes.first.path
                : '/storage/emulated/0';
            final downloadDir = Directory(p.join(base, 'Download'));
            await downloadDir.create(recursive: true);
            final rootPath = await downloadDir.resolveSymbolicLinks();
            final destination = p.join(rootPath, safeName);
            if (p.dirname(destination) != rootPath) {
              req.response.statusCode = HttpStatus.badRequest;
              await req.response.close();
              return;
            }
            if (req.contentLength > maxUploadBytes) {
              req.response.statusCode = 413;
              await req.response.close();
              return;
            }
            if (FileSystemEntity.typeSync(destination, followLinks: false) !=
                FileSystemEntityType.notFound) {
              req.response.statusCode = HttpStatus.conflict;
              await req.response.close();
              return;
            }
            final uploadFile = File(destination);
            IOSink? sink;
            var uploadCompleted = false;
            var uploadCreated = false;
            var received = 0;
            try {
              await uploadFile.create(exclusive: true);
              uploadCreated = true;
              final activeSink = uploadFile.openWrite(mode: FileMode.writeOnly);
              sink = activeSink;
              await for (final chunk in req) {
                received += chunk.length;
                if (received > maxUploadBytes) {
                  await activeSink.close();
                  sink = null;
                  req.response.statusCode = 413;
                  await req.response.close();
                  return;
                }
                activeSink.add(chunk);
              }
              await activeSink.flush();
              await activeSink.close();
              sink = null;
              uploadCompleted = true;
            } finally {
              try { await sink?.close(); } catch (_) {}
              if (!uploadCompleted && uploadCreated) {
                try { await uploadFile.delete(); } catch (_) {}
              }
            }
            unawaited(_sysChannel.invokeMethod('scanMediaFile', {'path': destination}).catchError((_) {}));
            unawaited(_loadEntries());
            req.response.statusCode = HttpStatus.created;
            req.response.write('Uploaded');
            await req.response.close();
            return;
          }

          if (req.method != 'GET' || req.uri.path != '/') {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          final directory = Directory(_currentPath);
          final items = directory.existsSync()
              ? directory.listSync(followLinks: false).whereType<File>().toList()
              : <File>[];
          final rows = items.map((file) {
            final name = _htmlEscape(p.basename(file.path));
            final path = Uri.encodeComponent(file.path);
            return '<div style="padding:8px;border-bottom:1px solid #1E293B">📄 $name <a style="color:#26E7FF;float:right" href="/download?token=$token&amp;path=$path">Download</a></div>';
          }).join();
          req.response.headers.contentType = ContentType.html;
          req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
          req.response.headers.set('x-content-type-options', 'nosniff');
          req.response.write('<html><body style="background:#050B14;color:#fff;font-family:sans-serif;padding:24px"><h2>ORIXON Wi-Fi File Hub</h2><input type="file" id="f"><button onclick="const x=document.getElementById(\'f\');if(x.files.length){fetch(\'/upload?token=$token&name=\'+encodeURIComponent(x.files[0].name),{method:\'POST\',body:x.files[0]}).then(r=>{if(!r.ok)throw Error(r.status);location.reload()}).catch(e=>alert(\'Upload failed: \'+e))}">Upload to ORIXON</button><hr>$rows</body></html>');
          await req.response.close();
        } catch (_) {
          try {
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
          } catch (_) {}
        }
      });
      if (mounted) setState(() => _httpShareRunning = true);
      var autoStop = true;
      try {
        final db = widget.database;
        if (db != null) {
          final rows = await db.select(db.appSettings).get();
          for (final row in rows) {
            if (row.key == 'System & Advanced::Share Hub 15m Auto-Stop') {
              autoStop = row.value != 'false';
              break;
            }
          }
        }
      } catch (_) {}
      _shareAutoStopTimer?.cancel();
      if (autoStop) {
        _shareAutoStopTimer = Timer(
          const Duration(minutes: 15),
          () => _toggleHttpShare(false),
        );
      }
      _showSnack(
        autoStop
            ? 'Protected Wi-Fi Share started. It will stop automatically in 15 minutes.'
            : 'Protected Wi-Fi Share started.',
      );
    } catch (e) {
      _httpShareToken = null;
      _showSnack('Wi-Fi Share error: $e');
    }
  }

  void _showFtpClientComingSoon() {
    _showSnack('FTP Client is being implemented with encrypted FTPS support.');
  }

  Future<void> _toggleLanRadar(bool enable) async {
    if (!enable) {
      _lanBroadcastTimer?.cancel();
      _lanRadarSocket?.close();
      _lanRadarSocket = null;
      if (mounted) setState(() => _lanRadarRunning = false);
      return;
    }
    try {
      await _detectLocalIp();
      if (!_httpShareRunning) {
        await _toggleHttpShare(true);
        if (!_httpShareRunning) return;
      }
      _lanRadarSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 48888, reuseAddress: true)..broadcastEnabled = true;
      _lanRadarSocket!.listen((ev) {
        if (ev == RawSocketEvent.read) {
          final dg = _lanRadarSocket?.receive();
          if (dg == null || dg.address.address == _localIp) return;
          final msg = utf8.decode(dg.data, allowMalformed: true);
          if (msg.startsWith('ORIXON_PEER|')) {
            final parts = msg.split('|');
            if (mounted) setState(() => _lanPeers[dg.address.address] = _LanPeer(name: parts.length > 1 ? parts[1] : 'ORIXON', ip: dg.address.address, httpPort: _httpPort));
          }
        }
      });
      _lanBroadcastTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        try { _lanRadarSocket?.send(utf8.encode('ORIXON_PEER|ORIXON|$_httpPort'), InternetAddress('255.255.255.255'), 48888); } catch (_) {}
      });
      if (mounted) setState(() => _lanRadarRunning = true);
    } catch (_) {}
  }

  Widget _buildLeftSliderRail(_StorageVolumeInfo vol) {
    return Container(
      color: const Color(0xFF070D19),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OrixonLogoBackButton(
                onPressed: widget.onBack ??
                    () => Navigator.of(context).maybePop(),
                size: 26,
              ),
              const SizedBox(width: 10),
              const Text(
                'FILE HUB',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.2,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: _surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(vol.name, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                    Text('${_formatBytes(vol.freeBytes)} Free', style: const TextStyle(fontSize: 10.5, color: _cyan, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: vol.ratio,
                    minHeight: 5,
                    backgroundColor: Colors.white12,
                    color: _cyan,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ListView.separated(
              itemCount: _visibleSections.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, idx) {
                final sec = _visibleSections[idx];
                final selected = _activeSection == sec;
                return FocusableActionDetector(
                  onShowFocusHighlight: (_) {},
                  child: InkWell(
                    borderRadius: BorderRadius.circular(13),
                    onTap: () {
                      setState(() => _activeSection = sec);
                      _loadEntries();
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        gradient: selected
                            ? LinearGradient(colors: [sec.color.withValues(alpha: 0.28), Colors.transparent])
                            : null,
                        color: selected ? null : Colors.white.withValues(alpha: 0.02),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(
                          color: selected ? sec.color : Colors.transparent,
                          width: 1.4,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(sec.icon, color: selected ? sec.color : Colors.white70, size: 20),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  sec.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: selected ? FontWeight.w900 : FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),

                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  

  

  Widget _buildShareHubPane() {
    final files = _selectedPaths.where((p0) => FileSystemEntity.isFileSync(p0)).toList();
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            _shareCard(
              icon: Icons.public_rounded,
              title: 'Cloud Relay (Send & Receive)',
              subtitle: 'Uploads to an external hosting service. Anyone with the link/token may download; do not share confidential files.',
              badge: files.isEmpty ? 'TAP TO PICK FILE' : 'READY (${files.length})',
              color: const Color(0xFF20C6B7),
              active: true,
              onTap: () => _shareViaGlobalCloudLink(files),
            ),
            _shareCard(
              icon: Icons.cloud_download_rounded,
              title: 'Receive File by Link',
              subtitle: 'Receive files from external HTTPS links or secure share tokens',
              badge: 'EXTERNAL RELAY',
              color: const Color(0xFFA855F7),
              active: true,
              onTap: _receiveFileFromLinkDialog,
            ),
            _shareCard(
              icon: Icons.wifi_tethering_rounded,
              title: 'Android Share Sheet',
              subtitle: 'Share through Android-supported apps and available device destinations',
              badge: files.isEmpty ? 'TAP TO PICK FILE' : 'READY (${files.length})',
              color: _cyan,
              active: true,
              onTap: () async {
                if (files.isEmpty) {
                  try {
                    final picked = await FilePicker.pickFiles();
                    if (picked.isNotEmpty) {
                      final paths = picked.map((e) => e.path).whereType<String>().toList();
                      if (paths.isNotEmpty) {
                        await _shareNative(paths);
                      }
                    }
                  } catch (_) {}
                } else {
                  await _shareNative(files);
                }
              },
            ),
            _shareCard(
              icon: Icons.language_rounded,
              title: 'Wi-Fi Web Portal (Send & Receive)',
              subtitle: _httpShareRunning
                  ? 'Open http://$_localIp:$_httpPort/?token=$_httpShareToken on your Wi-Fi browser'
                  : 'Start protected local web server for browser upload & download',
              badge: _httpShareRunning ? 'ACTIVE • :$_httpPort' : 'TAP TO START',
              color: const Color(0xFF34D399),
              active: _httpShareRunning,
              onTap: () => _toggleHttpShare(!_httpShareRunning),
            ),
            _shareCard(
              icon: Icons.wifi_tethering_rounded,
              title: 'Hotspot Settings',
              subtitle: 'Open Android hotspot and Wi-Fi sharing controls',
              badge: 'DEVICE SETTINGS',
              color: const Color(0xFF20C6B7),
              active: false,
              onTap: _openHotspotSettings,
            ),
            _shareCard(
              icon: Icons.dns_rounded,
              title: 'FTP Client (In Development)',
              subtitle: 'Connect to an FTP / FTPS server to browse and transfer files',
              badge: 'COMING SOON',
              color: _gold,
              active: false,
              onTap: _showFtpClientComingSoon,
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: _surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _lanRadarRunning ? _cyan : Colors.white12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.radar_rounded, color: _cyan),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Same-Network ORIXON Radar (Auto-Discover Devices on Wi-Fi)',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                    ),
                  ),
                  Switch(value: _lanRadarRunning, onChanged: _toggleLanRadar),
                ],
              ),
              Text(
                _lanPeers.isEmpty
                    ? (_lanRadarRunning
                          ? 'Scanning Wi-Fi ($_localIp)... Turn ON Radar on your other ORIXON device.'
                          : 'Enable Radar to automatically connect two ORIXON devices on the same Wi-Fi.')
                    : 'Found ${_lanPeers.length} ORIXON device(s) on your network:',
                style: const TextStyle(fontSize: 11.5, color: Colors.white60),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _shareCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required String badge,
    required Color color,
    required bool active,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: 280,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: active ? color.withValues(alpha: 0.16) : _surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: active ? color : Colors.white12, width: active ? 1.6 : 1.0),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Icon(icon, color: color, size: 28),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(badge, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: color)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text(subtitle, style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRightFilePane() {
    if (_activeSection == _FileSection.shareHub) {
      return _buildShareHubPane();
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          decoration: const BoxDecoration(
            color: Color(0xFF08101E),
            border: Border(bottom: BorderSide(color: Colors.white10)),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  if (_activeSection == _FileSection.explorer)
                    IconButton(
                      tooltip: 'Up One Folder',
                      onPressed: () {
                        final parent = p.dirname(_currentPath);
                        if (parent != _currentPath && Directory(parent).existsSync()) {
                          setState(() => _currentPath = parent);
                          _loadEntries();
                        }
                      },
                      icon: const Icon(Icons.arrow_upward_rounded, size: 18, color: _cyan),
                    ),
                  if (_activeSection == _FileSection.explorer && !Platform.isAndroid)
                    IconButton(
                      tooltip: 'Choose Folder',
                      onPressed: _chooseAccessibleFolder,
                      icon: const Icon(Icons.folder_open_rounded, size: 19, color: _cyan),
                    ),
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (v) { _searchQuery = v; _loadEntries(); },
                        style: const TextStyle(fontSize: 12.5),
                        decoration: InputDecoration(
                          hintText: 'Search in ${_activeSection == _FileSection.explorer ? p.basename(_currentPath) : _activeSection.title}...',
                          prefixIcon: const Icon(Icons.search, size: 17, color: _cyan),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                          filled: true,
                          fillColor: _surface,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'New Folder',
                    onPressed: _activeSection == _FileSection.explorer
                        ? _createNewFolder
                        : null,
                    icon: const Icon(Icons.create_new_folder_rounded, color: _cyan),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'File tools',
                    color: _surface,
                    onSelected: (value) {
                      if (value == 'duplicates') _findDuplicateFiles();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'duplicates',
                        child: Text('Find Duplicate Files'),
                      ),
                    ],
                    icon: const Icon(Icons.more_vert_rounded, color: _cyan),
                  ),
                  IconButton(
                    tooltip: _showHidden ? 'Hide Hidden Files' : 'Show Hidden Files',
                    onPressed: () async {
                      setState(() => _showHidden = !_showHidden);
                      final db = widget.database;
                      if (db != null) {
                        try {
                          await db.into(db.appSettings).insertOnConflictUpdate(
                            AppSettingsCompanion.insert(
                              key: 'Media Hub & Storage::Show hidden files',
                              value: _showHidden ? 'true' : 'false',
                              category: 'Media Hub & Storage',
                            ),
                          );
                        } catch (_) {}
                      }
                      await _loadEntries();
                    },
                    icon: Icon(
                      _showHidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                      color: _showHidden ? _cyan : Colors.white54,
                    ),
                  ),
                  IconButton(
                    tooltip: _gridView ? 'List View' : 'Grid View',
                    onPressed: () => setState(() => _gridView = !_gridView),
                    icon: Icon(_gridView ? Icons.view_list_rounded : Icons.grid_view_rounded, color: _cyan),
                  ),
                  if (!_hasAllFilesAccess)
                    FilledButton.tonal(
                      onPressed: _requestFullStoragePermission,
                      child: const Text('Allow Storage'),
                    ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: _cleanJunkFiles,
                    icon: const Icon(Icons.cleaning_services_rounded, size: 15),
                    label: const Text('Clean Junk', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
              if (_selectedPaths.isNotEmpty || _clipboardPaths.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (_selectedPaths.isNotEmpty) ...[
                      FilledButton.tonalIcon(
                        onPressed: _createZipFromSelected,
                        icon: const Icon(Icons.folder_zip_rounded, size: 15),
                        label: Text('ZIP (${_selectedPaths.length})'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _shareNative(_selectedPaths.toList()),
                        icon: const Icon(Icons.share_rounded, size: 15),
                        label: const Text('ORIXON SHARE'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => setState(() {
                          _clipboardPaths..clear()..addAll(_selectedPaths);
                          _clipboardIsCut = false;
                          _selectedPaths.clear();
                        }),
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const Text('Copy'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => setState(() {
                          _clipboardPaths..clear()..addAll(_selectedPaths);
                          _clipboardIsCut = true;
                          _selectedPaths.clear();
                        }),
                        icon: const Icon(Icons.content_cut_rounded, size: 15),
                        label: const Text('Move'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _deleteSelected,
                        icon: const Icon(Icons.delete_outline, size: 15, color: Colors.redAccent),
                        label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                      ),
                    ],
                    if (_clipboardPaths.isNotEmpty)
                      FilledButton.icon(
                        onPressed: _pasteClipboardHere,
                        icon: const Icon(Icons.content_paste_rounded, size: 15),
                        label: Text('Paste (${_clipboardPaths.length}) Here'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: _cyan))
              : _entries.isEmpty
                  ? const Center(child: Text('No files in this section', style: TextStyle(color: Colors.white54)))
                  : _gridView
                      ? GridView.builder(
                          padding: const EdgeInsets.all(16),
                          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 190,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 1.25,
                          ),
                          itemCount: _entries.length,
                          itemBuilder: (_, idx) => _buildFileTile(_entries[idx], isGrid: true),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: _entries.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, idx) => _buildFileTile(_entries[idx], isGrid: false),
                        ),
        ),
      ],
    );
  }

  Widget _buildFileTile(FileSystemEntity ent, {required bool isGrid}) {
    final isDir = ent is Directory;
    final ext = p.extension(ent.path).toLowerCase();
    final sel = _selectedPaths.contains(ent.path);
    final icon = isDir
        ? Icons.folder_rounded
        : (ext == '.zip'
              ? Icons.folder_zip_rounded
              : (_matchesSection(ent.path, _FileSection.videos)
                    ? Icons.play_circle_fill_rounded
                    : Icons.insert_drive_file_rounded));
    final color = isDir ? _cyan : (ext == '.zip' ? const Color(0xFF60A5FA) : const Color(0xFFD552FF));

    if (isGrid) {
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _onTapEntity(ent),
        onLongPress: () => setState(() => sel ? _selectedPaths.remove(ent.path) : _selectedPaths.add(ent.path)),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: sel ? const Color(0xFF17314F) : _surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: sel ? _cyan : Colors.white10),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 34),
              const SizedBox(height: 8),
              Text(p.basename(ent.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
              Text(isDir ? 'Folder' : _formatBytes(_safeSize(ent as File)), style: const TextStyle(fontSize: 10, color: Colors.white54)),
            ],
          ),
        ),
      );
    }

    return ListTile(
      dense: true,
      tileColor: sel ? const Color(0xFF17314F) : _surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: sel ? _cyan : Colors.white10),
      ),
      onTap: () => _onTapEntity(ent),
      leading: Checkbox(
        value: sel,
        onChanged: (v) => setState(() => v == true ? _selectedPaths.add(ent.path) : _selectedPaths.remove(ent.path)),
      ),
      title: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(p.basename(ent.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      subtitle: Text(isDir ? 'Folder • ${ent.path}' : '${_formatBytes(_safeSize(ent as File))} • ${ext.isEmpty ? "FILE" : ext.substring(1).toUpperCase()}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isDir && ext == '.zip')
            TextButton(onPressed: () => _onTapEntity(ent), child: const Text('Extract')),
          if (!isDir && (ext == '.m3u' || ext == '.m3u8'))
            TextButton(onPressed: () => _importM3uToLiveTv(ent as File), child: const Text('Import TV')),
          if (!isDir)
            IconButton(onPressed: () => _shareNative([ent.path]), icon: const Icon(Icons.share_outlined, size: 18)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vol = _volumes.isNotEmpty
        ? _volumes.first
        : const _StorageVolumeInfo(
            name: 'Internal Storage',
            path: '/storage/emulated/0',
            totalBytes: 0,
            freeBytes: 0,
          );

    return Scaffold(
      backgroundColor: _bg,
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0.6, -0.5),
            radius: 1.2,
            colors: [Color(0xFF0E1729), _bg],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 680;
              if (isCompact) {
                return Column(
                  children: [
                    SizedBox(
                      height: 48,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        itemCount: _visibleSections.length + 1,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          if (idx == 0) {
                            return OrixonLogoBackButton(
                              onPressed: _handleFileHubBack,
                              size: 28,
                            );
                          }
                          final sec = _visibleSections[idx - 1];
                          return ChoiceChip(
                            selected: _activeSection == sec,
                            avatar: Icon(sec.icon, size: 15, color: sec.color),
                            label: Text(sec.title, style: const TextStyle(fontSize: 11.5)),
                            onSelected: (_) { setState(() => _activeSection = sec); _loadEntries(); },
                          );
                        },
                      ),
                    ),
                    const Divider(height: 1, color: Colors.white10),
                    Expanded(child: _buildRightFilePane()),
                  ],
                );
              }

              final railW = (constraints.maxWidth * 0.27).clamp(225.0, 290.0);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: railW, child: _buildLeftSliderRail(vol)),
                  Container(width: 1, color: Colors.white10),
                  Expanded(child: _buildRightFilePane()),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
).firstMatch(rangeHeader.trim());
              if (match == null || fileLength == 0) {
                req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
                req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$fileLength');
                await req.response.close();
                return;
              }
              final first = match.group(1) ?? '';
              final last = match.group(2) ?? '';
              if (first.isEmpty) {
                final suffixLength = int.tryParse(last);
                if (suffixLength == null || suffixLength <= 0) {
                  req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
                  req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$fileLength');
                  await req.response.close();
                  return;
                }
                start = (fileLength - suffixLength).clamp(0, fileLength);
              } else {
                start = int.tryParse(first) ?? fileLength;
                end = last.isEmpty ? fileLength - 1 : (int.tryParse(last) ?? -1);
              }
              if (start >= fileLength || end < start) {
                req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
                req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$fileLength');
                await req.response.close();
                return;
              }
              end = end.clamp(0, fileLength - 1);
              statusCode = HttpStatus.partialContent;
            }
            req.response.statusCode = statusCode;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(HttpHeaders.contentLengthHeader, '${end - start + 1}');
            if (statusCode == HttpStatus.partialContent) {
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-$end/$fileLength',
              );
            }
            final extension = p.extension(resolvedFile).toLowerCase();
            final mimeType = switch (extension) {
              '.mp4' | '.m4v' => 'video/mp4',
              '.mkv' => 'video/x-matroska',
              '.webm' => 'video/webm',
              '.mov' => 'video/quicktime',
              '.mp3' => 'audio/mpeg',
              '.m4a' => 'audio/mp4',
              '.aac' => 'audio/aac',
              '.flac' => 'audio/flac',
              _ => 'application/octet-stream',
            };
            req.response.headers.set(HttpHeaders.contentTypeHeader, mimeType);
            req.response.headers.set(
              'content-disposition',
              'attachment; filename="${Uri.encodeComponent(p.basename(resolvedFile))}"',
            );
            req.response.headers.set('x-content-type-options', 'nosniff');
            await req.response.addStream(sharedFile.openRead(start, end + 1));
            await req.response.close();
            return;
          }

          if (req.method == 'POST' && req.uri.path == '/upload') {
            const maxUploadBytes = 100 * 1024 * 1024;
            final rawName = req.uri.queryParameters['name'] ?? 'upload.bin';
            final safeName = p.basename(rawName).replaceAll(RegExp(r'[\\\\/:*?"<>|]'), '_');
            if (safeName.isEmpty || safeName == '.' || safeName == '..') {
              req.response.statusCode = HttpStatus.badRequest;
              await req.response.close();
              return;
            }
            final base = _volumes.isNotEmpty
                ? _volumes.first.path
                : '/storage/emulated/0';
            final downloadDir = Directory(p.join(base, 'Download'));
            await downloadDir.create(recursive: true);
            final rootPath = await downloadDir.resolveSymbolicLinks();
            final destination = p.join(rootPath, safeName);
            if (p.dirname(destination) != rootPath) {
              req.response.statusCode = HttpStatus.badRequest;
              await req.response.close();
              return;
            }
            if (req.contentLength > maxUploadBytes) {
              req.response.statusCode = 413;
              await req.response.close();
              return;
            }
            if (FileSystemEntity.typeSync(destination, followLinks: false) !=
                FileSystemEntityType.notFound) {
              req.response.statusCode = HttpStatus.conflict;
              await req.response.close();
              return;
            }
            final uploadFile = File(destination);
            IOSink? sink;
            var uploadCompleted = false;
            var uploadCreated = false;
            var received = 0;
            try {
              await uploadFile.create(exclusive: true);
              uploadCreated = true;
              final activeSink = uploadFile.openWrite(mode: FileMode.writeOnly);
              sink = activeSink;
              await for (final chunk in req) {
                received += chunk.length;
                if (received > maxUploadBytes) {
                  await activeSink.close();
                  sink = null;
                  req.response.statusCode = 413;
                  await req.response.close();
                  return;
                }
                activeSink.add(chunk);
              }
              await activeSink.flush();
              await activeSink.close();
              sink = null;
              uploadCompleted = true;
            } finally {
              try { await sink?.close(); } catch (_) {}
              if (!uploadCompleted && uploadCreated) {
                try { await uploadFile.delete(); } catch (_) {}
              }
            }
            unawaited(_loadEntries());
            req.response.statusCode = HttpStatus.created;
            req.response.write('Uploaded');
            await req.response.close();
            return;
          }

          if (req.method != 'GET' || req.uri.path != '/') {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          final directory = Directory(_currentPath);
          final items = directory.existsSync()
              ? directory.listSync(followLinks: false).whereType<File>().toList()
              : <File>[];
          final rows = items.map((file) {
            final name = _htmlEscape(p.basename(file.path));
            final path = Uri.encodeComponent(file.path);
            return '<div style="padding:8px;border-bottom:1px solid #1E293B">📄 $name <a style="color:#26E7FF;float:right" href="/download?token=$token&amp;path=$path">Download</a></div>';
          }).join();
          req.response.headers.contentType = ContentType.html;
          req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
          req.response.headers.set('x-content-type-options', 'nosniff');
          req.response.write('<html><body style="background:#050B14;color:#fff;font-family:sans-serif;padding:24px"><h2>ORIXON Wi-Fi File Hub</h2><input type="file" id="f"><button onclick="const x=document.getElementById(\'f\');if(x.files.length){fetch(\'/upload?token=$token&name=\'+encodeURIComponent(x.files[0].name),{method:\'POST\',body:x.files[0]}).then(r=>{if(!r.ok)throw Error(r.status);location.reload()}).catch(e=>alert(\'Upload failed: \'+e))}">Upload to ORIXON</button><hr>$rows</body></html>');
          await req.response.close();
        } catch (_) {
          try {
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
          } catch (_) {}
        }
      });
      if (mounted) setState(() => _httpShareRunning = true);
      var autoStop = true;
      try {
        final db = widget.database;
        if (db != null) {
          final rows = await db.select(db.appSettings).get();
          for (final row in rows) {
            if (row.key == 'System & Advanced::Share Hub 15m Auto-Stop') {
              autoStop = row.value != 'false';
              break;
            }
          }
        }
      } catch (_) {}
      _shareAutoStopTimer?.cancel();
      if (autoStop) {
        _shareAutoStopTimer = Timer(
          const Duration(minutes: 15),
          () => _toggleHttpShare(false),
        );
      }
      _showSnack(
        autoStop
            ? 'Protected Wi-Fi Share started. It will stop automatically in 15 minutes.'
            : 'Protected Wi-Fi Share started.',
      );
    } catch (e) {
      _httpShareToken = null;
      _showSnack('Wi-Fi Share error: $e');
    }
  }

  void _showFtpClientComingSoon() {
    _showSnack('FTP Client is being implemented with encrypted FTPS support.');
  }

  Future<void> _toggleLanRadar(bool enable) async {
    if (!enable) {
      _lanBroadcastTimer?.cancel();
      _lanRadarSocket?.close();
      _lanRadarSocket = null;
      if (mounted) setState(() => _lanRadarRunning = false);
      return;
    }
    try {
      await _detectLocalIp();
      if (!_httpShareRunning) {
        await _toggleHttpShare(true);
        if (!_httpShareRunning) return;
      }
      _lanRadarSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 48888, reuseAddress: true)..broadcastEnabled = true;
      _lanRadarSocket!.listen((ev) {
        if (ev == RawSocketEvent.read) {
          final dg = _lanRadarSocket?.receive();
          if (dg == null || dg.address.address == _localIp) return;
          final msg = utf8.decode(dg.data, allowMalformed: true);
          if (msg.startsWith('ORIXON_PEER|')) {
            final parts = msg.split('|');
            if (mounted) setState(() => _lanPeers[dg.address.address] = _LanPeer(name: parts.length > 1 ? parts[1] : 'ORIXON', ip: dg.address.address, httpPort: _httpPort));
          }
        }
      });
      _lanBroadcastTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        try { _lanRadarSocket?.send(utf8.encode('ORIXON_PEER|ORIXON|$_httpPort'), InternetAddress('255.255.255.255'), 48888); } catch (_) {}
      });
      if (mounted) setState(() => _lanRadarRunning = true);
    } catch (_) {}
  }

  Widget _buildLeftSliderRail(_StorageVolumeInfo vol) {
    return Container(
      color: const Color(0xFF070D19),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OrixonLogoBackButton(
                onPressed: widget.onBack ??
                    () => Navigator.of(context).maybePop(),
                size: 26,
              ),
              const SizedBox(width: 10),
              const Text(
                'FILE HUB',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.2,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: _surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(vol.name, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                    Text('${_formatBytes(vol.freeBytes)} Free', style: const TextStyle(fontSize: 10.5, color: _cyan, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: vol.ratio,
                    minHeight: 5,
                    backgroundColor: Colors.white12,
                    color: _cyan,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ListView.separated(
              itemCount: _visibleSections.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, idx) {
                final sec = _visibleSections[idx];
                final selected = _activeSection == sec;
                return FocusableActionDetector(
                  onShowFocusHighlight: (_) {},
                  child: InkWell(
                    borderRadius: BorderRadius.circular(13),
                    onTap: () {
                      setState(() => _activeSection = sec);
                      _loadEntries();
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        gradient: selected
                            ? LinearGradient(colors: [sec.color.withValues(alpha: 0.28), Colors.transparent])
                            : null,
                        color: selected ? null : Colors.white.withValues(alpha: 0.02),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(
                          color: selected ? sec.color : Colors.transparent,
                          width: 1.4,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(sec.icon, color: selected ? sec.color : Colors.white70, size: 20),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  sec.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: selected ? FontWeight.w900 : FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),

                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  

  

  Widget _buildShareHubPane() {
    final files = _selectedPaths.where((p0) => FileSystemEntity.isFileSync(p0)).toList();
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            _shareCard(
              icon: Icons.public_rounded,
              title: 'Cloud Relay (Send & Receive)',
              subtitle: 'Uploads to an external hosting service. Anyone with the link/token may download; do not share confidential files.',
              badge: files.isEmpty ? 'TAP TO PICK FILE' : 'READY (${files.length})',
              color: const Color(0xFF20C6B7),
              active: true,
              onTap: () => _shareViaGlobalCloudLink(files),
            ),
            _shareCard(
              icon: Icons.cloud_download_rounded,
              title: 'Receive File by Link',
              subtitle: 'Receive files from external HTTPS links or secure share tokens',
              badge: 'EXTERNAL RELAY',
              color: const Color(0xFFA855F7),
              active: true,
              onTap: _receiveFileFromLinkDialog,
            ),
            _shareCard(
              icon: Icons.wifi_tethering_rounded,
              title: 'Android Share Sheet',
              subtitle: 'Share through Android-supported apps and available device destinations',
              badge: files.isEmpty ? 'TAP TO PICK FILE' : 'READY (${files.length})',
              color: _cyan,
              active: true,
              onTap: () async {
                if (files.isEmpty) {
                  try {
                    final picked = await FilePicker.pickFiles();
                    if (picked.isNotEmpty) {
                      final paths = picked.map((e) => e.path).whereType<String>().toList();
                      if (paths.isNotEmpty) {
                        await _shareNative(paths);
                      }
                    }
                  } catch (_) {}
                } else {
                  await _shareNative(files);
                }
              },
            ),
            _shareCard(
              icon: Icons.language_rounded,
              title: 'Wi-Fi Web Portal (Send & Receive)',
              subtitle: _httpShareRunning
                  ? 'Open http://$_localIp:$_httpPort/?token=$_httpShareToken on your Wi-Fi browser'
                  : 'Start protected local web server for browser upload & download',
              badge: _httpShareRunning ? 'ACTIVE • :$_httpPort' : 'TAP TO START',
              color: const Color(0xFF34D399),
              active: _httpShareRunning,
              onTap: () => _toggleHttpShare(!_httpShareRunning),
            ),
            _shareCard(
              icon: Icons.wifi_tethering_rounded,
              title: 'Hotspot Settings',
              subtitle: 'Open Android hotspot and Wi-Fi sharing controls',
              badge: 'DEVICE SETTINGS',
              color: const Color(0xFF20C6B7),
              active: false,
              onTap: _openHotspotSettings,
            ),
            _shareCard(
              icon: Icons.dns_rounded,
              title: 'FTP Client (In Development)',
              subtitle: 'Connect to an FTP / FTPS server to browse and transfer files',
              badge: 'COMING SOON',
              color: _gold,
              active: false,
              onTap: _showFtpClientComingSoon,
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: _surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _lanRadarRunning ? _cyan : Colors.white12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.radar_rounded, color: _cyan),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Same-Network ORIXON Radar (Auto-Discover Devices on Wi-Fi)',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                    ),
                  ),
                  Switch(value: _lanRadarRunning, onChanged: _toggleLanRadar),
                ],
              ),
              Text(
                _lanPeers.isEmpty
                    ? (_lanRadarRunning
                          ? 'Scanning Wi-Fi ($_localIp)... Turn ON Radar on your other ORIXON device.'
                          : 'Enable Radar to automatically connect two ORIXON devices on the same Wi-Fi.')
                    : 'Found ${_lanPeers.length} ORIXON device(s) on your network:',
                style: const TextStyle(fontSize: 11.5, color: Colors.white60),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _shareCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required String badge,
    required Color color,
    required bool active,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: 280,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: active ? color.withValues(alpha: 0.16) : _surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: active ? color : Colors.white12, width: active ? 1.6 : 1.0),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Icon(icon, color: color, size: 28),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(badge, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: color)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text(subtitle, style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRightFilePane() {
    if (_activeSection == _FileSection.shareHub) {
      return _buildShareHubPane();
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          decoration: const BoxDecoration(
            color: Color(0xFF08101E),
            border: Border(bottom: BorderSide(color: Colors.white10)),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  if (_activeSection == _FileSection.explorer)
                    IconButton(
                      tooltip: 'Up One Folder',
                      onPressed: () {
                        final parent = p.dirname(_currentPath);
                        if (parent != _currentPath && Directory(parent).existsSync()) {
                          setState(() => _currentPath = parent);
                          _loadEntries();
                        }
                      },
                      icon: const Icon(Icons.arrow_upward_rounded, size: 18, color: _cyan),
                    ),
                  if (_activeSection == _FileSection.explorer && !Platform.isAndroid)
                    IconButton(
                      tooltip: 'Choose Folder',
                      onPressed: _chooseAccessibleFolder,
                      icon: const Icon(Icons.folder_open_rounded, size: 19, color: _cyan),
                    ),
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (v) { _searchQuery = v; _loadEntries(); },
                        style: const TextStyle(fontSize: 12.5),
                        decoration: InputDecoration(
                          hintText: 'Search in ${_activeSection == _FileSection.explorer ? p.basename(_currentPath) : _activeSection.title}...',
                          prefixIcon: const Icon(Icons.search, size: 17, color: _cyan),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                          filled: true,
                          fillColor: _surface,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'New Folder',
                    onPressed: _activeSection == _FileSection.explorer
                        ? _createNewFolder
                        : null,
                    icon: const Icon(Icons.create_new_folder_rounded, color: _cyan),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'File tools',
                    color: _surface,
                    onSelected: (value) {
                      if (value == 'duplicates') _findDuplicateFiles();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'duplicates',
                        child: Text('Find Duplicate Files'),
                      ),
                    ],
                    icon: const Icon(Icons.more_vert_rounded, color: _cyan),
                  ),
                  IconButton(
                    tooltip: _showHidden ? 'Hide Hidden Files' : 'Show Hidden Files',
                    onPressed: () async {
                      setState(() => _showHidden = !_showHidden);
                      final db = widget.database;
                      if (db != null) {
                        try {
                          await db.into(db.appSettings).insertOnConflictUpdate(
                            AppSettingsCompanion.insert(
                              key: 'Media Hub & Storage::Show hidden files',
                              value: _showHidden ? 'true' : 'false',
                              category: 'Media Hub & Storage',
                            ),
                          );
                        } catch (_) {}
                      }
                      await _loadEntries();
                    },
                    icon: Icon(
                      _showHidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                      color: _showHidden ? _cyan : Colors.white54,
                    ),
                  ),
                  IconButton(
                    tooltip: _gridView ? 'List View' : 'Grid View',
                    onPressed: () => setState(() => _gridView = !_gridView),
                    icon: Icon(_gridView ? Icons.view_list_rounded : Icons.grid_view_rounded, color: _cyan),
                  ),
                  if (!_hasAllFilesAccess)
                    FilledButton.tonal(
                      onPressed: _requestFullStoragePermission,
                      child: const Text('Allow Storage'),
                    ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: _cleanJunkFiles,
                    icon: const Icon(Icons.cleaning_services_rounded, size: 15),
                    label: const Text('Clean Junk', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
              if (_selectedPaths.isNotEmpty || _clipboardPaths.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (_selectedPaths.isNotEmpty) ...[
                      FilledButton.tonalIcon(
                        onPressed: _createZipFromSelected,
                        icon: const Icon(Icons.folder_zip_rounded, size: 15),
                        label: Text('ZIP (${_selectedPaths.length})'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _shareNative(_selectedPaths.toList()),
                        icon: const Icon(Icons.share_rounded, size: 15),
                        label: const Text('ORIXON SHARE'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => setState(() {
                          _clipboardPaths..clear()..addAll(_selectedPaths);
                          _clipboardIsCut = false;
                          _selectedPaths.clear();
                        }),
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const Text('Copy'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => setState(() {
                          _clipboardPaths..clear()..addAll(_selectedPaths);
                          _clipboardIsCut = true;
                          _selectedPaths.clear();
                        }),
                        icon: const Icon(Icons.content_cut_rounded, size: 15),
                        label: const Text('Move'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _deleteSelected,
                        icon: const Icon(Icons.delete_outline, size: 15, color: Colors.redAccent),
                        label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                      ),
                    ],
                    if (_clipboardPaths.isNotEmpty)
                      FilledButton.icon(
                        onPressed: _pasteClipboardHere,
                        icon: const Icon(Icons.content_paste_rounded, size: 15),
                        label: Text('Paste (${_clipboardPaths.length}) Here'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: _cyan))
              : _entries.isEmpty
                  ? const Center(child: Text('No files in this section', style: TextStyle(color: Colors.white54)))
                  : _gridView
                      ? GridView.builder(
                          padding: const EdgeInsets.all(16),
                          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 190,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 1.25,
                          ),
                          itemCount: _entries.length,
                          itemBuilder: (_, idx) => _buildFileTile(_entries[idx], isGrid: true),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: _entries.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, idx) => _buildFileTile(_entries[idx], isGrid: false),
                        ),
        ),
      ],
    );
  }

  Widget _buildFileTile(FileSystemEntity ent, {required bool isGrid}) {
    final isDir = ent is Directory;
    final ext = p.extension(ent.path).toLowerCase();
    final sel = _selectedPaths.contains(ent.path);
    final icon = isDir
        ? Icons.folder_rounded
        : (ext == '.zip'
              ? Icons.folder_zip_rounded
              : (_matchesSection(ent.path, _FileSection.videos)
                    ? Icons.play_circle_fill_rounded
                    : Icons.insert_drive_file_rounded));
    final color = isDir ? _cyan : (ext == '.zip' ? const Color(0xFF60A5FA) : const Color(0xFFD552FF));

    if (isGrid) {
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _onTapEntity(ent),
        onLongPress: () => setState(() => sel ? _selectedPaths.remove(ent.path) : _selectedPaths.add(ent.path)),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: sel ? const Color(0xFF17314F) : _surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: sel ? _cyan : Colors.white10),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 34),
              const SizedBox(height: 8),
              Text(p.basename(ent.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
              Text(isDir ? 'Folder' : _formatBytes(_safeSize(ent as File)), style: const TextStyle(fontSize: 10, color: Colors.white54)),
            ],
          ),
        ),
      );
    }

    return ListTile(
      dense: true,
      tileColor: sel ? const Color(0xFF17314F) : _surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: sel ? _cyan : Colors.white10),
      ),
      onTap: () => _onTapEntity(ent),
      leading: Checkbox(
        value: sel,
        onChanged: (v) => setState(() => v == true ? _selectedPaths.add(ent.path) : _selectedPaths.remove(ent.path)),
      ),
      title: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(p.basename(ent.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      subtitle: Text(isDir ? 'Folder • ${ent.path}' : '${_formatBytes(_safeSize(ent as File))} • ${ext.isEmpty ? "FILE" : ext.substring(1).toUpperCase()}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isDir && ext == '.zip')
            TextButton(onPressed: () => _onTapEntity(ent), child: const Text('Extract')),
          if (!isDir && (ext == '.m3u' || ext == '.m3u8'))
            TextButton(onPressed: () => _importM3uToLiveTv(ent as File), child: const Text('Import TV')),
          if (!isDir)
            IconButton(onPressed: () => _shareNative([ent.path]), icon: const Icon(Icons.share_outlined, size: 18)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vol = _volumes.isNotEmpty
        ? _volumes.first
        : const _StorageVolumeInfo(
            name: 'Internal Storage',
            path: '/storage/emulated/0',
            totalBytes: 0,
            freeBytes: 0,
          );

    return Scaffold(
      backgroundColor: _bg,
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0.6, -0.5),
            radius: 1.2,
            colors: [Color(0xFF0E1729), _bg],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 680;
              if (isCompact) {
                return Column(
                  children: [
                    SizedBox(
                      height: 48,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        itemCount: _visibleSections.length + 1,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          if (idx == 0) {
                            return OrixonLogoBackButton(
                              onPressed: _handleFileHubBack,
                              size: 28,
                            );
                          }
                          final sec = _visibleSections[idx - 1];
                          return ChoiceChip(
                            selected: _activeSection == sec,
                            avatar: Icon(sec.icon, size: 15, color: sec.color),
                            label: Text(sec.title, style: const TextStyle(fontSize: 11.5)),
                            onSelected: (_) { setState(() => _activeSection = sec); _loadEntries(); },
                          );
                        },
                      ),
                    ),
                    const Divider(height: 1, color: Colors.white10),
                    Expanded(child: _buildRightFilePane()),
                  ],
                );
              }

              final railW = (constraints.maxWidth * 0.27).clamp(225.0, 290.0);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: railW, child: _buildLeftSliderRail(vol)),
                  Container(width: 1, color: Colors.white10),
                  Expanded(child: _buildRightFilePane()),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
