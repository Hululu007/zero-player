enum LegadoPackageKind {
  books('小说书源'),
  rss('订阅源'),
  speech('在线朗读引擎');

  const LegadoPackageKind(this.label);
  final String label;
}

/// Published JSON files in aoaostar/legado on the release branch. The
/// upstream directory lists 856adf0e twice under different author names.
enum LegadoPackage {
  curated('71e56d4f', 'XIU2 精品书源', LegadoPackageKind.books),
  ice('4dc410d1', '破冰书源', LegadoPackageKind.books),
  romance('e3e5d620', '关耳女频', LegadoPackageKind.books),
  shidahuilang('e29e19ee', 'shidahuilang 书源', LegadoPackageKind.books),
  sanwu('2a1f129b', '三舞313 书源', LegadoPackageKind.books),
  open('3bb7b751', '开源阅读软件书源', LegadoPackageKind.books),
  all('b778fe6b', '全量书源', LegadoPackageKind.books),
  directory('c5791307', '阅读 APP 源目录', LegadoPackageKind.rss),
  wiki('9955b83c', '阅读 APP 使用文档', LegadoPackageKind.rss),
  sanwuTts('19db2f5e', '三舞313', LegadoPackageKind.speech),
  moonTts('856adf0e', '月下自酌 / 纵横不败', LegadoPackageKind.speech),
  flowerTts('a03fcd8c', '暗香', LegadoPackageKind.speech),
  cloudTts('12212706', '千仞云', LegadoPackageKind.speech),
  jiluTts('5d6324c5', '墨迹染流年 · 姬鲁', LegadoPackageKind.speech);

  const LegadoPackage(this.id, this.name, this.kind);
  final String id, name;
  final LegadoPackageKind kind;

  Uri url({bool pages = false}) => pages
      ? Uri.https('legado.aoaostar.com', '/sources/$id.json')
      : Uri.https(
          'raw.githubusercontent.com',
          '/aoaostar/legado/release/sources/$id.json',
        );

  // Only the two published locations of this exact package are aliases.
  // A voice collection is installed separately from book subscriptions.
  static Uri? alternateSubscription(Uri uri) {
    final file = match(uri);
    if (file == null || file.kind == LegadoPackageKind.speech) return null;
    return file.url(pages: uri == file.url());
  }

  static LegadoPackage? match(Uri uri) => values
      .where((entry) => entry.url() == uri || entry.url(pages: true) == uri)
      .firstOrNull;
}
