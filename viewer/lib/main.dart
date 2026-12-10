import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'discovery.dart';
import 'favorites.dart';
import 'protocol.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSize = 2;
  runApp(const RemoteViewerApp());
}

class RemoteViewerApp extends StatelessWidget {
  const RemoteViewerApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Remote Viewer',
        theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
        home: const ViewerPage(),
      );
}

class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key});
  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  final host = TextEditingController();
  final port = TextEditingController(text: '5901');
  final password = TextEditingController();
  final connection = RemoteConnection();
  final discovery = HostDiscovery();
  final transform = TransformationController();
  final favoriteStore = FavoriteStore();
  List<FavoriteHost> _favorites = [];
  bool _favoritesReady = false;
  bool _busy = false;
  bool _rememberPassword = false;
  String? _selectedName;
  TransportMode transport = TransportMode.tcp;

  @override
  void initState() {
    super.initState();
    connection.addListener(_refresh);
    discovery.addListener(_refresh);
    discovery.scan();
    _run('Could not load favorites', () async {
      final favorites = await favoriteStore.load();
      if (!mounted) return;
      _favorites = favorites;
      _favoritesReady = true;
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    connection.removeListener(_refresh);
    discovery.removeListener(_refresh);
    connection.dispose();
    discovery.dispose();
    host.dispose();
    port.dispose();
    password.dispose();
    transform.dispose();
    super.dispose();
  }

  FavoriteHost? get _enteredHost {
    final address = host.text.trim();
    final number = int.tryParse(port.text.trim());
    if (address.isEmpty || number == null || number < 1 || number > 65535) {
      return null;
    }
    return FavoriteHost(address: address, port: number, name: _selectedName);
  }

  FavoriteHost? _favoriteFor(FavoriteHost? endpoint) =>
      _favorites.where((favorite) => favorite.key == endpoint?.key).firstOrNull;

  void _notice(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _run(
    String errorMessage,
    Future<void> Function() operation,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (_) {
      if (mounted) _notice(errorMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _updateFavorites(List<FavoriteHost> favorites) async {
    await favoriteStore.save(favorites);
    if (mounted) _favorites = favorites;
  }

  void _endpointEdited(String _) {
    setState(() {
      password.clear();
      _rememberPassword = false;
      _selectedName = null;
    });
  }

  Future<void> _selectHost(FavoriteHost selected) async {
    await _run('Could not read the saved password. Enter it to connect.', () async {
      final favorite = _favoriteFor(selected);
      host.text = selected.address;
      port.text = selected.port.toString();
      password.clear();
      _rememberPassword = favorite?.hasPassword ?? false;
      _selectedName = selected.name;
      if (favorite != null && favorite.hasPassword) {
        final saved = await favoriteStore.readPassword(favorite);
        if (!mounted) return;
        password.text = saved ?? '';
        _rememberPassword = saved != null;
      }
    });
  }

  Future<void> _toggleFavorite(FavoriteHost endpoint) async {
    await _run('Could not update favorites', () async {
      final existing = _favoriteFor(endpoint);
      if (existing == null) {
        await _updateFavorites([..._favorites, endpoint]);
        return;
      }
      if (existing.hasPassword) await favoriteStore.deletePassword(existing);
      await _updateFavorites(
        _favorites.where((favorite) => favorite.key != existing.key).toList(),
      );
      if (mounted && _enteredHost?.key == existing.key) {
        if (_rememberPassword) password.clear();
        _rememberPassword = false;
      }
    });
  }

  Future<void> _setRememberPassword(bool remember) async {
    final favorite = _favoriteFor(_enteredHost);
    if (!remember && favorite != null && favorite.hasPassword) {
      await _run('Could not forget the saved password', () async {
        await favoriteStore.deletePassword(favorite);
        await _updateFavorites([
          for (final entry in _favorites)
            if (entry.key == favorite.key) entry.withPassword(false) else entry,
        ]);
        if (mounted) _rememberPassword = false;
      });
    } else {
      setState(() => _rememberPassword = remember);
    }
  }

  Future<void> _connect() async {
    if (_busy) return;
    final endpoint = _enteredHost;
    if (endpoint == null) {
      _notice('Enter a host and valid port');
      return;
    }
    await _run('Could not read or save the password', () async {
      final favorite = _favoriteFor(endpoint);
      var enteredPassword = password.text;
      if (_rememberPassword &&
          enteredPassword.isEmpty &&
          favorite != null &&
          favorite.hasPassword) {
        enteredPassword = await favoriteStore.readPassword(favorite) ?? '';
      }
      if (!mounted) return;
      transform.value = Matrix4.identity();
      final authenticated = await connection.connect(
        endpoint.address,
        endpoint.port,
        enteredPassword,
        transport: transport,
      );
      if (!mounted || !authenticated) return;
      password.clear();
      if (!_rememberPassword) return;

      await favoriteStore.writePassword(endpoint, enteredPassword);
      if (favorite?.hasPassword == true) return;
      try {
        await _updateFavorites([
          ..._favorites.where((entry) => entry.key != endpoint.key),
          (favorite ?? endpoint).withPassword(true),
        ]);
      } catch (_) {
        await favoriteStore.deletePassword(endpoint);
        rethrow;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final enteredHost = _enteredHost;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote Viewer', overflow: TextOverflow.ellipsis),
        actions: [
          if (connection.connected) ...[
            IconButton(
              tooltip: 'Saved screenshots',
              onPressed: () {
                connection.loadSnapshots();
                Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => ScreenshotPage(connection: connection),
                ));
              },
              icon: const Icon(Icons.photo_library_outlined),
            ),
            IconButton(
              tooltip: 'Fit to screen',
              onPressed: () => transform.value = Matrix4.identity(),
              icon: const Icon(Icons.fit_screen),
            ),
            IconButton(
              tooltip: 'Disconnect',
              onPressed: () {
                connection.disconnect();
                transform.value = Matrix4.identity();
              },
              icon: const Icon(Icons.close),
            ),
          ],
          _VersionLabels(connection: connection),
        ],
      ),
      body: connection.connected
          ? Column(
              children: [
                Expanded(
                  child: Container(
                    color: Colors.black,
                    child: Center(
                      child: connection.jpeg == null
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 16),
                                Text(
                                  connection.status,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ],
                            )
                          : InteractiveViewer(
                              transformationController: transform,
                              minScale: 1,
                              maxScale: 6,
                              constrained: true,
                              child: SizedBox.expand(
                                child: Image.memory(
                                  connection.jpeg!,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                  filterQuality: FilterQuality.low,
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
                if (!landscape)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      'Connected • ${connection.fps} FPS • ${connection.width}×${connection.height}',
                    ),
                  ),
              ],
            )
          : SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_favorites.isNotEmpty) ...[
                          const Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              'Favorites',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          for (final favorite in _favorites)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(favorite.name ?? favorite.endpoint),
                              subtitle: favorite.name == null
                                  ? null
                                  : Text(favorite.endpoint),
                              onTap: _busy ? null : () => _selectHost(favorite),
                              trailing: _favoriteButton(favorite),
                            ),
                          const Divider(height: 24),
                        ],
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Hosts on your network',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Scan again',
                              onPressed:
                                  discovery.scanning ? null : discovery.scan,
                              icon: const Icon(Icons.refresh),
                            ),
                          ],
                        ),
                        if (discovery.scanning)
                          const LinearProgressIndicator()
                        else if (discovery.hosts.isEmpty)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                discovery.error ?? 'No RVHost devices found',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          )
                        else
                          ...discovery.hosts.map((found) {
                            final endpoint = FavoriteHost(
                              address: found.address,
                              port: found.port,
                              name: found.name,
                            );
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.computer),
                              title: Text(found.name),
                              subtitle: Text(endpoint.endpoint),
                              onTap: _busy ? null : () => _selectHost(endpoint),
                              trailing: _favoriteButton(endpoint),
                            );
                          }),
                        const Divider(height: 32),
                        TextField(
                          controller: host,
                          enabled: !_busy,
                          onChanged: _endpointEdited,
                          decoration: const InputDecoration(
                            labelText: 'Host',
                            hintText: '192.168.1.25',
                          ),
                        ),
                        TextField(
                          controller: port,
                          enabled: !_busy,
                          onChanged: _endpointEdited,
                          decoration: const InputDecoration(labelText: 'Port'),
                          keyboardType: TextInputType.number,
                        ),
                        TextField(
                          controller: password,
                          enabled: !_busy,
                          decoration: const InputDecoration(
                            labelText: 'Password',
                          ),
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          onSubmitted: (_) => _connect(),
                        ),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: const Text('Save password in favorites'),
                          value: _rememberPassword,
                          onChanged: !_busy && _favoritesReady && enteredHost != null
                              ? (value) => _setRememberPassword(value ?? false)
                              : null,
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<TransportMode>(
                          initialValue: transport,
                          decoration: const InputDecoration(
                            labelText: 'Connection transport',
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: TransportMode.tcp,
                              child: Text('TCP'),
                            ),
                            DropdownMenuItem(
                              value: TransportMode.webRtc,
                              child: Text('WebRTC (LAN)'),
                            ),
                          ],
                          onChanged: _busy
                              ? null
                              : (value) {
                                  if (value != null) {
                                    setState(() => transport = value);
                                  }
                                },
                        ),
                        const SizedBox(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            FilledButton(
                              onPressed: _busy ? null : _connect,
                              child: const Text('Connect'),
                            ),
                            _favoriteButton(enteredHost),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(connection.status),
                        if (Platform.isAndroid)
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Text(
                              'Pinch to zoom and drag to pan. Gestures stay on this device.',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _favoriteButton(FavoriteHost? endpoint) {
    final favorite = _favoriteFor(endpoint);
    return IconButton(
      tooltip: favorite == null
          ? 'Add to favorites'
          : favorite.hasPassword
              ? 'Remove favorite and saved password'
              : 'Remove favorite',
      onPressed: !_busy && _favoritesReady && endpoint != null
          ? () => _toggleFavorite(endpoint)
          : null,
      icon: Icon(favorite == null ? Icons.star_border : Icons.star),
    );
  }
}

class _VersionLabels extends StatelessWidget {
  const _VersionLabels({required this.connection});

  final RemoteConnection connection;

  static const clientVersion = String.fromEnvironment(
    'RV_VIEWER_VERSION',
    defaultValue: 'development',
  );

  @override
  Widget build(BuildContext context) {
    final serverVersion =
        connection.serverVersion ?? (connection.connected ? 'Unknown' : '—');
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, end: 12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 112),
        child: DefaultTextStyle(
          style: Theme.of(context).textTheme.labelSmall!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('Client $clientVersion'),
              Text('Server $serverVersion'),
            ],
          ),
        ),
      ),
    );
  }
}

class ScreenshotPage extends StatefulWidget {
  const ScreenshotPage({super.key, required this.connection});
  final RemoteConnection connection;

  @override
  State<ScreenshotPage> createState() => _ScreenshotPageState();
}

class _ScreenshotPageState extends State<ScreenshotPage> {
  int? selected;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.connection,
        builder: (context, _) {
          final connection = widget.connection;
          return Scaffold(
            appBar: AppBar(
              title: const Text(
                'Saved screenshots',
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                IconButton(
                  tooltip: 'Refresh',
                  onPressed:
                      connection.connected ? connection.loadSnapshots : null,
                  icon: const Icon(Icons.refresh),
                ),
                _VersionLabels(connection: connection),
              ],
            ),
            body: !connection.connected
                ? const Center(child: Text('Disconnected'))
                : Column(
                    children: [
                      if (selected != null)
                        Expanded(
                          flex: 3,
                          child: Container(
                            width: double.infinity,
                            color: Colors.black,
                            child: connection.snapshotJpeg == null
                                ? Center(
                                    child: Text(
                                      connection.snapshotStatus ?? 'Loading…',
                                      style:
                                          const TextStyle(color: Colors.white),
                                    ),
                                  )
                                : InteractiveViewer(
                                    minScale: 1,
                                    maxScale: 6,
                                    child: Image.memory(
                                      connection.snapshotJpeg!,
                                      fit: BoxFit.contain,
                                    ),
                                  ),
                          ),
                        ),
                      if (connection.snapshotStatus != null && selected == null)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(connection.snapshotStatus!),
                        ),
                      Expanded(
                        flex: 2,
                        child: ListView.builder(
                          itemCount: connection.snapshotIds.length,
                          itemBuilder: (context, index) {
                            final id = connection.snapshotIds[index];
                            final time = DateTime.fromMicrosecondsSinceEpoch(id)
                                .toLocal();
                            return ListTile(
                              selected: id == selected,
                              leading: const Icon(Icons.image_outlined),
                              title: Text(time.toString().split('.').first),
                              onTap: () {
                                setState(() => selected = id);
                                connection.loadSnapshot(id);
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
          );
        },
      );
}
