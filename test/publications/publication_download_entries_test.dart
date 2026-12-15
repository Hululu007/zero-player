import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/publications/data/publication_download_filter.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/presentation/publication_catalog_cards.dart';

void main() {
  test('format and download route must match the same entry', () {
    final edition = PublicationEdition(
      id: 'mixed',
      title: 'Mixed',
      candidates: [
        AcquisitionCandidate(
          source: 'direct',
          format: PublicationFormat.pdf,
          link: Uri.https('catalogue.test', '/file'),
        ),
      ],
      resources: [
        PublicationResource(
          source: 'share',
          label: '夸克网盘',
          format: PublicationFormat.epub,
          link: Uri.https('pan.quark.cn', '/s/example'),
        ),
        PublicationResource(
          source: 'direct',
          label: 'Kindle',
          link: Uri.https('catalogue.test', '/ebook.AZW3'),
        ),
        PublicationResource.lookup(
          source: 'lookup',
          link: Uri.https('catalogue.test', '/detail.zip'),
        ),
      ],
    );
    bool found(PublicationDownloadFilter route, PublicationFormat format) =>
        route.matches(edition, format: format);
    expect(
      found(PublicationDownloadFilter.direct, PublicationFormat.pdf),
      isTrue,
    );
    expect(
      found(PublicationDownloadFilter.direct, PublicationFormat.epub),
      isFalse,
    );
    expect(
      found(PublicationDownloadFilter.quark, PublicationFormat.epub),
      isTrue,
    );
    expect(
      found(PublicationDownloadFilter.cloud, PublicationFormat.pdf),
      isFalse,
    );
    expect(
      found(PublicationDownloadFilter.direct, PublicationFormat.mobi),
      isTrue,
    );
    expect(
      found(PublicationDownloadFilter.all, PublicationFormat.zip),
      isFalse,
    );
  });

  testWidgets('catalogue cards open deferred and secondary guest entries', (
    tester,
  ) async {
    final page = Uri.https('catalogue.test', '/book');
    final external = PublicationResource(
      source: 'sample',
      link: Uri.https('catalogue.test', '/external'),
      label: '其他网盘',
    );
    final lookup = PublicationResource.lookup(source: 'sample', link: page);
    final guest = PublicationResource(
      source: 'sample',
      link: Uri.https('pan.quark.cn', '/s/testbook'),
      label: '夸克网盘',
      canListFiles: true,
    );
    final calls = <(PublicationResource, bool)>[];

    Future<void> show(List<PublicationResource> resources) => tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: PublicationWorkCard(
            key: ValueKey(resources.first.link),
            editions: [
              PublicationEdition(
                id: 'sample',
                title: '红楼梦',
                page: page,
                resources: resources,
              ),
            ],
            featured: false,
            initiallyExpanded: true,
            covers: null,
            allowed: (_) => true,
            sourceName: (_) => '示例目录',
            onBuy: (_, _) {},
            onResource: (_, resource, external) =>
                calls.add((resource, external)),
            onPage: (_) {},
            onFind: (_) {},
            onAddToList: (_) {},
            isLocal: (_, _) => false,
          ),
        ),
      ),
    );

    await show([lookup]);
    await tester.tap(find.text('查看下载入口'));
    await show([external, guest]);
    expect(find.text('打开夸克网盘'), findsNothing);
    await tester.tap(find.text('查看夸克网盘文件'));
    expect(calls, [(lookup, false), (guest, false)]);
  });
}
