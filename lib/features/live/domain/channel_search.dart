import 'channel_identity.dart';
import 'live_channel.dart';
import 'sports_channels.dart';

/// Search public labels only, excluding stream URLs and request headers.
final class ChannelSearch {
  ChannelSearch(String query)
    : _terms = _normalize(
        query,
      ).split(_spaces).where((word) => word.isNotEmpty).toSet();

  static final _spaces = RegExp(r'\s+');
  static final _numbered = RegExp(r'(cctv|央视|中央|fm|am|cnr)[\s_-]*(?=\d)');
  static final _plus = RegExp(r'(?<=\d)\s*(?:plus|\+)');
  final Set<String> _terms;
  bool get isEmpty => _terms.isEmpty;

  static String _normalize(String text) => text
      .toLowerCase()
      .replaceAll('＋', '+')
      .replaceAllMapped(
        _numbered,
        (m) => switch (m[1]) {
          '央视' || '中央' => 'cctv',
          _ => m[1]!,
        },
      )
      .replaceAll(_plus, '+');

  bool matches(LiveChannel channel, {Iterable<String> tags = const []}) {
    if (_terms.isEmpty) return true;
    final remaining = {..._terms};
    for (final field in _fields(channel, tags)) {
      if (field.isEmpty) continue;
      final text = _normalize(field);
      remaining.removeWhere(text.contains);
      if (remaining.isEmpty) return true;
    }
    return false;
  }

  Iterable<String> _fields(LiveChannel c, Iterable<String> tags) sync* {
    yield c.name;
    yield channelDisplayName(c.name);
    yield c.listName;
    yield* tags;
    for (final entry in c.entries) {
      if (!identical(entry, c)) {
        yield entry.name;
        yield entry.listName;
      }
      yield entry.group;
      yield* entry.metadata.categories;
      yield* entry.metadata.languages;
      yield* entry.health.languages;
      yield* entry.metadata.countries;
      yield entry.health.resolution?.isNotEmpty == true
          ? entry.health.resolution!
          : entry.metadata.resolution;
    }
    yield* sportsChannelTags(c);
  }
}
