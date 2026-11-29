import 'package:orixon/features/live_tv/data/models/m3u_channel.dart';

class ExistingPlaylistChannel {
  final int id;
  final String tvgId;
  final String streamUrl;

  const ExistingPlaylistChannel({
    required this.id,
    required this.tvgId,
    required this.streamUrl,
  });
}

class PlaylistChannelMatchException implements Exception {
  final String message;

  const PlaylistChannelMatchException(this.message);

  @override
  String toString() => 'PlaylistChannelMatchException: $message';
}

class PlaylistChannelMatcher {
  const PlaylistChannelMatcher();

  /// Match by a unique tvg-id first, then by a unique exact stream URL.
  /// Channel names are deliberately never used as identity.
  Map<int, int> match({
    required List<M3uChannel> incoming,
    required List<ExistingPlaylistChannel> existing,
  }) {
    final incomingById = <String, List<int>>{};
    final existingById = <String, List<ExistingPlaylistChannel>>{};
    final incomingByUrl = <String, List<int>>{};
    final existingByUrl = <String, List<ExistingPlaylistChannel>>{};

    for (var i = 0; i < incoming.length; i++) {
      final channel = incoming[i];
      if (channel.tvgId.trim().isNotEmpty) {
        incomingById.putIfAbsent(channel.tvgId.trim(), () => []).add(i);
      }
      incomingByUrl.putIfAbsent(channel.streamUrl, () => []).add(i);
    }
    for (final channel in existing) {
      if (channel.tvgId.trim().isNotEmpty) {
        existingById.putIfAbsent(channel.tvgId.trim(), () => []).add(channel);
      }
      existingByUrl.putIfAbsent(channel.streamUrl, () => []).add(channel);
    }

    final matches = <int, int>{};
    final usedExistingIds = <int>{};

    for (var i = 0; i < incoming.length; i++) {
      final source = incoming[i];
      ExistingPlaylistChannel? candidate;

      final id = source.tvgId.trim();
      if (id.isNotEmpty &&
          incomingById[id]?.length == 1 &&
          existingById[id]?.length == 1) {
        candidate = existingById[id]!.single;
      }

      // URL is the deterministic fallback when the ID is absent, changed,
      // or ambiguous. It must be unique on both sides.
      if (candidate == null) {
        final incomingUrls = incomingByUrl[source.streamUrl] ?? const [];
        final existingUrls = existingByUrl[source.streamUrl] ?? const [];
        if (existingUrls.isNotEmpty) {
          if (incomingUrls.length != 1 || existingUrls.length != 1) {
            throw PlaylistChannelMatchException(
              'Ambiguous exact stream URL: ${source.streamUrl}',
            );
          }
          candidate = existingUrls.single;
        }
      }

      if (candidate != null) {
        if (!usedExistingIds.add(candidate.id)) {
          throw PlaylistChannelMatchException(
            'One existing channel would be matched more than once: ${candidate.id}',
          );
        }
        matches[i] = candidate.id;
      }
    }

    return Map.unmodifiable(matches);
  }
}
