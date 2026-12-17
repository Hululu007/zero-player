part of 'novel_legado_native_test.dart';

void _legadoChoices() {
  if (Platform.isWindows) {
    testWidgets(
      'original BXWX rank selector builds its default and selected listings',
      (_) async {
        final source = parseBookSourceRecord(
          _originalRule('www.bxwx.co', '选择榜单'),
          stageSearchSites: true,
        );
        final memory = LegadoSourceMemory();
        final http = MediaHttpClient();
        try {
          final client = LegadoBookClient(
            DocumentClient(http),
            scriptMemory: (_, _) => memory,
          );
          final token = CancellationToken();
          final entries = await client.categories(
            source,
            token,
            allowDiscoveryNetworkExpansion: false,
          );
          expect(entries.any((c) => c.address == '/full/xuanhuan/'), isTrue);
          expect(memory.choices.single.selected, '完结榜');
          await memory.choose('选择榜单', '热门榜', token.check);
          final other = await client.categories(
            source,
            token,
            allowDiscoveryNetworkExpansion: false,
          );
          expect(other.any((c) => c.address.startsWith('/full/')), isFalse);
          expect(other.last.address, '/btopallvisit/0/{{page}}.htm');
          expect(memory.choices.single.selected, '热门榜');
        } finally {
          http.close();
        }
      },
    );
  }

  testWidgets(
    'approved discover controls change the displayed category and reset after revocation',
    (tester) async {
      final temp = await VerifiedTempDirectory.create('legado-options-');
      const host = 'discover.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://$host',
        'bookSourceName': '榜单切换',
        'exploreUrl': r'''@js:
let tab=infoMap["选择榜单"];
infoMap.save();
JSON.stringify([
 {title:"选择榜单",type:"select",action:"java.refreshExplore()",chars:["新书榜","收藏榜","高H小说"],default:"新书榜"},
 {title:"无效选项",type:"select",action:"java.ajax('/unwanted')",chars:["其他"]},
 {title:"分类",url:null},
 {title:tab || "未选",url:tab==="收藏榜"?"/stars":"/recent"}
])''',
        'ruleExplore': {
          'bookList': 'li',
          'name': 'a@text',
          'bookUrl': 'a@href',
        },
        'ruleContent': {'content': 'p@text'},
      });
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final app = AppServices.scoped(
                temp.directory,
                AppDatabase.memory(),
              );
              try {
                await app.settings.load();
                await app.supervision.load();
                final repo = app.books;
                await repo.importSources([source]);
                Future<BookSourceEntry> current() async =>
                    (await repo.sourceEntry(BookKind.text, source.id))!;
                Future<void> enable() async => repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [await current()],
                );
                await enable();
                final entry = await current();
                expect(entry.rulesReviewed, isTrue);
                final token = CancellationToken();
                final categories = await repo.categories(
                  BookKind.text,
                  source.id,
                  token,
                );
                expect(categories.single.group, '分类');
                expect(categories.single.title, '新书榜');
                expect(repo.exploreChoices(source).single.values, [
                  '新书榜',
                  '收藏榜',
                ]);
                await expectLater(
                  repo.selectExploreChoice(source, '选择榜单', '其他', token),
                  throwsA(isA<ContentBlocked>()),
                );
                await tester.pumpWidget(
                  MaterialApp(
                    home: Scaffold(
                      body: BookDiscoveryView(
                        kind: BookKind.text,
                        repository: repo,
                        sources: [entry],
                        initialSourceId: source.id,
                        active: true,
                        onOpen: (_, {bool direct = false}) {},
                        onSearch: (_, _, _) {},
                        onSourceFavorite: (_, _) {},
                        onManage: () {},
                      ),
                    ),
                  ),
                );
                Future<void> waitFor(String label) async {
                  for (var n = 0; n < 80; n++) {
                    await tester.pump(const Duration(milliseconds: 50));
                    if (find.text(label).evaluate().isNotEmpty) return;
                  }
                  fail('missing $label; requests: ${site.requests}');
                }

                await waitFor('新书作品');
                await tester.tap(find.text('选择榜单 · 新书榜'));
                await tester.pumpAndSettle();
                await tester.tap(find.text('收藏榜'));
                await waitFor('收藏作品');
                expect(find.text('新书作品'), findsNothing);
                expect(repo.exploreChoices(source).single.selected, '收藏榜');
                expect(site.requests.map((u) => u.path), ['/recent', '/stars']);
                await tester.pumpWidget(const SizedBox());
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                expect(repo.exploreChoices(source), isEmpty);
                await enable();
                expect(
                  (await repo.categories(
                    BookKind.text,
                    source.id,
                    token,
                  )).single.title,
                  '新书榜',
                );
              } finally {
                await tester.pumpWidget(const SizedBox());
                await app.close();
              }
            },
            host: host,
            respond: (req) async {
              final title = req.uri.path == '/stars' ? '收藏作品' : '新书作品';
              req.response.headers.contentType = ContentType.html;
              req.response.write('<li><a href="/book">$title</a></li>');
              await req.response.close();
            },
          ),
          _LocalNetwork(),
        );
      } finally {
        await temp.delete();
      }
    },
  );
}
