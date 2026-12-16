/// Raw payload limits; persistent budgets count the encoded database bytes.
abstract final class BookResourceLimits {
  static const imageBytes = 4 * 1024 * 1024;
  static const chapterImageBytes = 48 * 1024 * 1024;
  static const chapterImages = 100;
  static const readingBytes = 24 * 1024 * 1024;
  static const offlineTextBytes = 384 * 1024 * 1024;
  static const privateVaultBytes = 192 * 1024 * 1024;
  static const offlineImageBytes = 192 * 1024 * 1024;
}

/// A local write cannot succeed by retrying the network or changing sources.
final class BookStorageFull extends FormatException {
  const BookStorageFull({bool private = false})
    : super(private ? '私密书架存储空间已满' : '离线正文空间已满');

  const BookStorageFull.disk() : super('设备存储空间已满');
}
