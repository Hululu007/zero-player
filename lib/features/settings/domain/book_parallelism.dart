import '../../books/domain/book.dart';
import 'task_pool.dart';

enum BookPool implements PoolOption {
  text(TaskGroup.reading, '章节下载', 8, 16),
  search(TaskGroup.reading, '书源搜索', 20, 24),
  discovery(TaskGroup.reading, '分类与发现', 12, 20),
  pages(TaskGroup.reading, '目录分页', 4, 8),
  editions(TaskGroup.reading, '阅读与详情换源', 12, 20),
  fallback(TaskGroup.reading, '下载换源搜索', 12, 20),
  aggregate(TaskGroup.reading, '最新章节聚合', 12, 20),
  sites(TaskGroup.reading, '手动网页抽查', 3, 6),
  autoSites(TaskGroup.reading, '后台网页抽查', 3, 3),
  translation(TaskGroup.reading, '整书翻译章节', 2, 2),
  writing(TaskGroup.reading, '分阶段写作章节', 2, 2),
  comic(TaskGroup.comics, '章节下载', 3, 5),
  images(TaskGroup.comics, '每章图片下载', 3, 5),
  imageLinks(TaskGroup.comics, '每章图片地址解析', 4, 4),
  comicSearch(TaskGroup.comics, '漫画搜索', 20, 24),
  comicDiscovery(TaskGroup.comics, '分类与发现', 12, 20),
  comicPages(TaskGroup.comics, '目录分页', 4, 8),
  comicEditions(TaskGroup.comics, '渠道版本检查', 12, 20),
  comicSites(TaskGroup.comics, '手动网页抽查', 3, 6),
  comicAutoSites(TaskGroup.comics, '后台网页抽查', 3, 3),
  audio(TaskGroup.audiobooks, '音频下载', 3, 6),
  audioSearch(TaskGroup.audiobooks, '听书搜索', 20, 24),
  audioDiscovery(TaskGroup.audiobooks, '分类与发现', 12, 20),
  audioFeatured(TaskGroup.audiobooks, '喜马拉雅精选分类', 8, 8),
  audioPages(TaskGroup.audiobooks, '目录分页', 4, 8),
  audioEditions(TaskGroup.audiobooks, '渠道版本检查', 12, 20),
  audioFallback(TaskGroup.audiobooks, '下载换源搜索', 12, 20),
  audioSites(TaskGroup.audiobooks, '手动网页抽查', 3, 6),
  audioAutoSites(TaskGroup.audiobooks, '后台网页抽查', 3, 3),
  audioVerify(TaskGroup.audiobooks, '离线音频核验', 8, 8),
  origin(TaskGroup.shared, '小说、漫画、听书同站请求总数', 6, 12);

  const BookPool(this.group, this.label, this.initial, this.maximum);
  @override
  final TaskGroup group;
  @override
  final String label;
  @override
  final int initial, maximum;

  static const legacy = {
    text,
    comic,
    audio,
    images,
    pages,
    editions,
    search,
    origin,
  };
  BookPool? get previous => switch (this) {
    comicSearch || audioSearch => search,
    comicPages || audioPages => pages,
    discovery ||
    comicDiscovery ||
    audioDiscovery ||
    comicEditions ||
    audioEditions ||
    fallback ||
    audioFallback ||
    aggregate => editions,
    _ => null,
  };
}

enum BookOperation {
  search(BookPool.search, BookPool.comicSearch, BookPool.audioSearch),
  discovery(
    BookPool.discovery,
    BookPool.comicDiscovery,
    BookPool.audioDiscovery,
  ),
  catalog(BookPool.pages, BookPool.comicPages, BookPool.audioPages),
  editions(BookPool.editions, BookPool.comicEditions, BookPool.audioEditions),
  sites(BookPool.sites, BookPool.comicSites, BookPool.audioSites),
  autoSites(
    BookPool.autoSites,
    BookPool.comicAutoSites,
    BookPool.audioAutoSites,
  );

  const BookOperation(this.text, this.comic, this.audio);
  final BookPool text, comic, audio;
  BookPool forKind(BookKind kind) => switch (kind) {
    BookKind.text => text,
    BookKind.comic => comic,
    BookKind.audio => audio,
  };
}

class BookParallelism {
  const BookParallelism() : _values = const {};
  BookParallelism.from(Object? value)
    : _values = {
        if (value is Map)
          for (final pool in BookPool.values)
            if ((value[pool.name] ?? value[pool.previous?.name])
                case final int n)
              pool: n.clamp(1, pool.maximum),
      };

  final Map<BookPool, int> _values;
  int operator [](BookPool pool) => _values[pool] ?? pool.initial;
  Map<String, int> toJson() => {
    for (final pool in BookPool.values) pool.name: this[pool],
  };

  static void validate(Object? value) {
    if (value is! Map) throw const FormatException('书籍并发配置无效');
    final keys = value.length == BookPool.legacy.length
        ? BookPool.legacy
        : BookPool.values;
    if (value.length != keys.length) {
      throw const FormatException('书籍并发配置不完整');
    }
    for (final pool in keys) {
      final n = value[pool.name];
      if (n is! int || n < 1 || n > pool.maximum) {
        throw const FormatException('书籍并发设置超出范围');
      }
    }
  }
}
