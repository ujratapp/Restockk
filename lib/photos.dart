import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

/// Photos: item pictures, bus number plate, boxes. Stored in the "photos" bucket.

/// Takes a photo (phone camera) or picks a picture file (computer / gallery).
/// Small and light: max 1280 px, JPEG quality 70.
Future<Uint8List?> pickPhoto(BuildContext context, {bool camera = true}) async {
  var useCamera = camera && (Platform.isAndroid || Platform.isIOS);
  if (camera && useCamera) {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_camera),
            title: const Text('Take photo'),
            onTap: () => Navigator.pop(c, 'camera'),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose from gallery'),
            onTap: () => Navigator.pop(c, 'gallery'),
          ),
        ]),
      ),
    );
    if (choice == null) return null;
    useCamera = choice == 'camera';
  }
  final x = await ImagePicker().pickImage(
    source: useCamera ? ImageSource.camera : ImageSource.gallery,
    maxWidth: 1280,
    maxHeight: 1280,
    imageQuality: 70,
  );
  if (x == null) return null;
  return x.readAsBytes();
}

/// Uploads to photos/<path> and returns the public link.
Future<String> uploadPhoto(Uint8List bytes, String path) async {
  final store = supabase.storage.from('photos');
  await store.uploadBinary(
    path,
    bytes,
    fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: true),
  );
  // ?v= makes phones load the new picture instead of an old cached one
  return '${store.getPublicUrl(path)}?v=${DateTime.now().millisecondsSinceEpoch}';
}

/// Bus number-plate and boxes photos are only needed for a few days (to check a
/// delivery). Photos older than [keepDays] in "dispatch/" (and old Tally test
/// files in "tests/") are deleted, so storage never fills up.
/// Runs at most once per app session; safe to call often.
const dispatchKeepDays = 7;
bool _cleanedThisSession = false;

Future<int> cleanOldDispatchPhotos({int keepDays = dispatchKeepDays}) async {
  if (_cleanedThisSession) return 0;
  _cleanedThisSession = true;
  final store = supabase.storage.from('photos');
  final cutoff = DateTime.now().toUtc().subtract(Duration(days: keepDays));
  var deleted = 0;
  try {
    for (final folder in const ['dispatch', 'tests']) {
      final files = await store.list(
        path: folder,
        searchOptions: SearchOptions(limit: 1000, sortBy: SortBy(column: 'created_at', order: 'asc')),
      );
      final old = [
        for (final f in files)
          if (f.id != null && (DateTime.tryParse(f.createdAt ?? '')?.isBefore(cutoff) ?? false)) '$folder/${f.name}'
      ];
      for (var i = 0; i < old.length; i += 100) {
        await store.remove(old.sublist(i, i + 100 > old.length ? old.length : i + 100));
      }
      deleted += old.length;
    }
  } catch (_) {
    _cleanedThisSession = false; // try again next time
  }
  return deleted;
}

/// A photo from a link, with a neat placeholder when there is none (or it does not load).
class NetPhoto extends StatelessWidget {
  final String? url;
  final double? width, height;
  final BoxFit fit;
  final IconData icon;
  const NetPhoto({super.key, this.url, this.width, this.height, this.fit = BoxFit.cover, this.icon = Icons.image_outlined});

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: width,
      height: height,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Icon(icon, size: 36, color: Colors.grey.shade500),
    );
    if (url == null || url!.isEmpty) return placeholder;
    return Image.network(
      url!,
      width: width,
      height: height,
      fit: fit,
      errorBuilder: (_, _, _) => placeholder,
      loadingBuilder: (c, child, p) => p == null ? child : placeholder,
    );
  }
}

/// Full-screen view of a photo (tap to close).
void showPhoto(BuildContext context, String url) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (c) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
        body: GestureDetector(
          onTap: () => Navigator.pop(c),
          child: Center(child: InteractiveViewer(child: Image.network(url))),
        ),
      ),
    ),
  );
}

/// Small photo thumbnail that opens full screen.
class PhotoThumb extends StatelessWidget {
  final String? url;
  final String label;
  const PhotoThumb({super.key, required this.url, required this.label});

  @override
  Widget build(BuildContext context) {
    if (url == null || url!.isEmpty) return const SizedBox.shrink();
    return InkWell(
      onTap: () => showPhoto(context, url!),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: NetPhoto(url: url, width: 120, height: 90),
        ),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 12)),
      ]),
    );
  }
}
