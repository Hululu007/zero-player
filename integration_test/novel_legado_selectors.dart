part of 'novel_legado_native_test.dart';

void _scriptFieldCases() {
  testWidgets(
    'quoted JSON and HTML fields and regex group URLs download distinct chapters',
    (_) async {
      const host = 'catalog.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '混合字段',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/search',
        'ruleSearch': {
          'bookList': r'$.items[*]',
          'name': r'@put:{"bid":"$.id"}$.name',
          'bookUrl':
              r"""@js:baseUrl.replace('/search','/book/@get:{bid}/{{$.slug}}')""",
        },
        'ruleBookInfo': {
          'intro': 'p@text',
          'tocUrl': r"""@js:"/index/{{@@a@data-id}}/list" """,
        },
        'ruleToc': {
          'chapterList': r':row\[(\d+)\|([^\]|]+)\|(\w+)(?:\|(\w+))?\]',
          'chapterName': r'@put:{"row":"$1"}$2@js:##{{book.name}}',
          'chapterUrl': r"""@js:
          var bid=baseUrl.match(/\d+/);
          java.put('bid',bid);
          '/$3?row=@get:{row}&v=$4'""",
        },
        'ruleContent': {
          'content':
              r"""p@text<js>java.get('bid')==='78' ? result.replace(/##/g,'##') : ''##提示词</js>""",
        },
      });
      await _verifySelectorDownload(host, source, (req) async {
        final r = req.response;
        r.headers.contentType = req.uri.path == '/search'
            ? ContentType.json
            : ContentType.html;
        final payload = switch (req.uri.path) {
          '/search' => '{"items":[{"id":78,"slug":"spring","name":"春秋"}]}',
          '/book/78/spring' => '<p>故事简介</p><a data-id="78">目录</a>',
          '/index/78/list' => 'row[1|春秋第一章|first|new]row[2|春秋第二章|second]',
          '/first'
              when req.uri.queryParameters['row'] == '1' &&
                  req.uri.queryParameters['v'] == 'new' =>
            '<p>第一章提示词正文</p><p>末段</p>',
          '/second'
              when req.uri.queryParameters['row'] == '2' &&
                  req.uri.queryParameters['v'] == '' =>
            '<p>第二章正文</p><p>末段</p>',
          _ => null,
        };
        if (payload == null) {
          r.statusCode = 404;
        } else {
          r.write(payload);
        }
        await r.close();
      });
    },
  );
  testWidgets(
    'script slots remain values in quoted, template and bare expressions',
    (_) async {
      const raw =
          r'''a'";java.ajax('/never'); // ${1+2} ` @get:{other} {{$.id}} $1\''';
      final source = parseBookSourceRecord({
        'bookSourceName': '脚本内数据',
        'bookSourceUrl': 'https://catalog.fixture.example',
        'searchUrl': '/find',
        'ruleContent': {
          'content': r'''@js:
        // Example: '{{$.id}}' and @get:{other} must not rewrite comments.
        const got=java.getString('$.text');
        const a='left{{$.text}}right'.slice(4,-5);
        const b="prefix:\"@get:{tag}\"";
        const c=`name:{{$.text}}/${1+2}`;
        const pairs=java.getElements(':key=(a|b)(z)?','key=a key=bz');
        const n={{$.id}};
        const id='{{$.id}}';
        const f=!{{$.flag}};
        const z='{{$.empty}}';
        (pairs.size()===2 && pairs[0][2]==='' && pairs[1][1]==='b' &&
          a===got && b==='prefix:"'+got+'"' && c==='name:'+got+'/3' &&
          n===7 && id==='7' && f && z==='' && 'x'.replace(/(x)/,'$1')==='x') ? '字段正确' : '字段错误';
      ''',
        },
      });
      final value = '$raw\n第二行';
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input: jsonEncode({
            'text': value,
            'id': 7,
            'flag': false,
            'empty': null,
          }),
          variables: {'tag': value, 'other': '错误'},
        ),
        CancellationToken(),
      );
      expect(page.content, '字段正确');
    },
  );
}

void _jsonRowDownload() {
  testWidgets('empty JSON rows and quoted book names survive script coercion', (
    _,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '空列表回退',
      'ruleContent': {'content': 'text'},
      'bookSourceUrl': 'https://nested.fixture.example',
      'searchUrl': '/find',
      'ruleSearch': {
        'bookList': r'''$.books<js>
            const fallback=java.getElements("data||data.list");
            const rows=result!="[]" ? result : fallback;
            if(!Array.isArray(rows)||rows.size()!==1||!rows.get(0).meta[0])
              throw Error("row access");
            rows.get(0).id+=1;
            JSON.parse(rows).map(o=>({title:o.name,id:o.id}))
          </js>''',
        'name': 'title',
        'bookUrl': r'/detail/{{$.id}}',
      },
    });
    const name = '春"秋\\记';
    final page = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input: jsonEncode({
          'books': [],
          'data': {
            'list': [
              {
                'name': name,
                'meta': [true, null],
                'id': 7,
              },
            ],
          },
        }),
      ),
      CancellationToken(),
    );
    expect(page.books.single.title, name);
    expect(page.books.single.uri.path, '/detail/8');
  });
  testWidgets(
    'JSON wrapper search and tuple pages retain row identity through offline download',
    (_) async {
      const host = 'nested.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '分组目录',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/find?key={{key}}',
        'ruleSearch': {
          'bookList': r'''data||data.books[*]
            @js:JSON.parse(result).map(o=>o)''',
          'name': 'title@put:{bid:bookId}',
          'author': 'author',
          'bookUrl': '/book/@get:{bid}',
        },
        'ruleBookInfo': {
          'init': r"$.data['title','intro','url']",
          'name': 'title',
          'intro': 'intro',
          'tocUrl': 'url',
        },
        'ruleToc': {
          'chapterList': r'''$.data||$.data.rows[*]<js>
            if (result.size() !== 1 || !String(result).includes(result.first()[0]))
              throw Error("chapter tuple");
            JSON.parse(result)
          </js>''',
          'chapterName': r'$[0]',
          'chapterUrl': r'$[1]',
          'nextTocUrl': r'$.more',
        },
        'ruleContent': {
          'content': r'''@js:
          const chapterInfo=java.getElement("$.data['title','id']");
          const parts=java.getElements("data||data.parts");
          const rows=java.getElements("$.data.parts[*]['text','type']");
          if (chapterInfo.title !== title || 'other' in chapterInfo ||
              parts.size() !== 2 || rows.size() !== 2 ||
              rows.get(0).text !== parts.get(0).text || 'extra' in rows.first())
              throw Error("JSON row structure");
          rows.map(row=>row.text).join("<br>")''',
        },
      });
      final paths = <String>[];
      await _verifySelectorDownload(host, source, (req) async {
        final path = req.uri.path;
        paths.add(path);
        final title = path == '/first' ? '第一章' : '第二章';
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(switch (path) {
            '/find' => {
              'data': {
                'title': '春秋推荐',
                'bookId': 9,
                'books': [
                  {'title': '春秋', 'author': '甲', 'bookId': 5},
                ],
              },
            },
            '/book/5' => {
              'data': {'title': '春秋', 'intro': '故事简介', 'url': '/toc'},
            },
            '/toc' => {
              'data': {
                'rows': [
                  ['第一章', '/first'],
                ],
              },
              'more': '/more',
            },
            '/more' => {
              'data': [
                ['第二章', '/second'],
              ],
            },
            '/first' || '/second' => {
              'data': {
                'title': title,
                'id': 1,
                'other': '其他字段',
                'parts': [
                  {'text': '$title正文', 'type': 1, 'extra': '广告'},
                  {'text': '末段', 'type': 2},
                ],
              },
            },
            _ => {'error': 'unexpected'},
          }),
        );
        await req.response.close();
      });
      expect(
        paths,
        containsAll(['/find', '/book/5', '/toc', '/more', '/first', '/second']),
      );
      expect(paths, isNot(contains('/book/9')));
    },
  );
}

void _jsonFilterDownload() {
  testWidgets(
    'filtered search, alternate catalog and conditional chapter pages download offline',
    (_) async {
      const host = 'filtered.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '分组筛选',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/find?q={{key}}',
        'ruleSearch': {
          'bookList': r'@JSon:$.*[?(@.novelName)]&&$.*[?(@.novelname)]',
          'name': 'novelName||novelname',
          'author': 'author',
          'bookUrl': 'url',
        },
        'ruleBookInfo': {
          'name': 'name',
          'intro': 'intro',
          'tocUrl':
              r"""$.sites[?(@.source=='local')].url||$.sites[?(@.source!='excluded')].url""",
        },
        'ruleToc': {
          'chapterList': r'''$.data.list[*].list[?(@.hasContent==1)]<js>
          const rows = java.getElements("$.data.list[*].list[?(@.kind in ['text','novel'] && @.name =~ /第.+章/)]");
          if(rows.size() !== 1 || rows.first().url !== result.first().url) throw Error("catalog filter");
          result
          </js>''',
          'chapterName': 'name',
          'chapterUrl': 'url',
          'nextTocUrl': r'$.links[?(@.rel=="next")].url',
        },
        'ruleContent': {'content': r'$.data[?(@.hasContent==1)].content'},
      });
      final paths = <String>[];
      await _verifySelectorDownload(host, source, (request) async {
        final path = request.uri.path;
        paths.add(path);
        final first = path == '/toc' || path == '/first';
        final title = first ? '第一章' : '第二章';
        final row = {
          'name': title,
          'url': first ? '/first' : '/second',
          'kind': 'text',
          'hasContent': first ? '1' : 1,
        };
        final body = {
          'hasContent': first ? 1 : '1',
          'content': '$title正文<br>末段',
        };
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(switch (path) {
            '/find' => {
              'hit': {
                'novelName': '春秋',
                'author': '甲',
                'url': '/book',
                'related': {'novelName': '春秋', 'url': '/wrong'},
              },
              'ads': [
                {'title': '广告', 'url': '/wrong'},
              ],
            },
            '/book' => {
              'name': '春秋',
              'intro': '故事简介',
              'sites': [
                {'source': 'excluded', 'url': '/wrong'},
                {'source': 'page', 'url': '/toc'},
              ],
            },
            '/toc' || '/more' => {
              'data': {
                'list': [
                  {
                    'list': first
                        ? row
                        : [
                            {'name': '分卷', 'hasContent': 0, 'url': '/wrong'},
                            row,
                          ],
                  },
                ],
              },
              'links': [
                {'rel': 'self', 'url': path},
                if (first) {'rel': 'next', 'url': '/more'},
              ],
            },
            '/first' || '/second' => {
              'data': first
                  ? [
                      {'hasContent': 0, 'content': '预览'},
                      body,
                    ]
                  : body,
            },
            _ => {'error': 'unexpected'},
          }),
        );
        await request.response.close();
      });
      expect(
        paths,
        containsAll(['/find', '/book', '/toc', '/more', '/first', '/second']),
      );
      expect(paths, isNot(contains('/wrong')));
    },
  );
}

void _legadoSelectors() {
  _jsonFilterDownload();
  _jsonRowDownload();
  _scriptFieldCases();
  _scriptSelectors();
  _detailRequests();
  testWidgets(
    'a recursive JSON catalog with per-chapter scripts keeps the first and last URL',
    (_) async {
      const host = 'catalog.fixture.example';
      final s = parseBookSourceRecord({
        'bookSourceName': '分卷',
        'bookSourceUrl': 'https://$host',
        'ruleToc': {
          'chapterList': r'$..[?(@.hasContent)]',
          'chapterName': r'$.name',
          'chapterUrl': r'''$.id@js:
          if(globalThis.previousId)throw Error('row state leaked');
          globalThis.previousId=result;
          baseUrl.replace(/index.html/,result)+'.html';''',
        },
        'ruleContent': {'content': r'$.data.content'},
      });
      final input = jsonEncode({
        'volumes': [
          for (var i = 0; i < 3; i++)
            {
              'list': [
                {'name': '卷$i'},
                for (var k = 1; k <= 200; k++)
                  {
                    'name': '第${i * 200 + k}章',
                    'id': i * 200 + k,
                    'hasContent': 1,
                  },
              ],
            },
        ],
      });
      final timer = Stopwatch()..start();
      final page = await runLegadoJob(
        LegadoJob(
          s,
          Uri.https(host, '/index.html'),
          LegadoOperation.toc,
          input: input,
        ),
        CancellationToken(),
      );
      debugPrint('600 scripted links in ${timer.elapsedMilliseconds} ms');
      expect(page.chapters, hasLength(600));
      for (final (index, item) in page.chapters.indexed) {
        expect(item.uri.path, '/${index + 1}.html');
        expect(item.title, '第${index + 1}章');
      }
    },
  );
  testWidgets(
    'JSON search, unquoted Open Graph and XPath full book survive offline reload',
    (_) async {
      const host = 'www.wzxywj.com';
      final source = parseBookSourceRecord(
        Platform.isWindows
            ? _originalRule(host, 'following-sibling::dd/a')
            : {
                'bookSourceName': '章节索引',
                'bookSourceUrl': 'https://$host',
                'searchUrl': '/api/search?q={{key}}',
                'ruleSearch': {
                  'bookList': r'$..search[*]',
                  'name': r'$.book_name',
                  'bookUrl': r'{{$.book_list_url}}',
                },
                'ruleBookInfo': {
                  'author': '[property=og:novel:author]@content',
                  'intro': '[property=og:description]@content',
                },
                'ruleToc': {
                  'chapterList':
                      '//*[@class="book"]//dt[2]/following-sibling::dd/a',
                  'chapterName': 'text',
                  'chapterUrl': 'href',
                },
                'ruleContent': {'content': 'id.content@p@html'},
              },
        stageSearchSites: true,
      );
      await _verifySelectorDownload(host, source, (req) async {
        final path = req.uri.path;
        req.response.headers.contentType = path == '/api/search'
            ? ContentType.json
            : ContentType.html;
        req.response.write(switch (path) {
          '/api/search' => jsonEncode({
            'data': {
              'search': [
                {'book_name': '春秋', 'author': '甲', 'book_list_url': '/book'},
              ],
            },
          }),
          '/book' =>
            '''<meta property="og:novel:book_name" content="春秋">
          <meta property="og:novel:author" content="甲">
          <meta property="og:description" content="故事简介">
          <div class="book"><dl><dt>最新</dt><dd><a href="/latest">第二章</a></dd>
          <dt>全部</dt><dd><a href="/first">第一章</a></dd><dd><a href="/second">第二章</a></dd></dl></div>''',
          '/first' || '/second' =>
            '<article id="content"><p>${path == '/first' ? '第一章' : '第二章'}正文</p><p>末段</p></article>',
          _ => '',
        });
        await req.response.close();
      });
    },
  );
  testWidgets('onclick search links lead to a separate index and offline chapters', (
    _,
  ) async {
    const host = 'm.suixkan.com';
    final source = parseBookSourceRecord(
      Platform.isWindows
          ? _originalRule(host, '##="newWebView')
          : {
              'bookSourceName': '点击搜索结果',
              'bookSourceUrl': 'https://$host',
              'searchUrl':
                  r'''/s/1.html?keyword={{key}}@js:java.put('key',key);result''',
              'ruleSearch': {
                'bookList':
                    r'''class.v-list-item@js:result.toArray().filter(x=>x.text().includes(java.get('key')))''',
                'bookUrl': r'''##="newWebView\('([^']+)'##$1###''',
                'name': '.v-title@text',
                'author': '.v-author@text',
                'intro': '.v-intro@text',
              },
              'ruleBookInfo': {'tocUrl': 'class.sumchapter@a@href'},
              'ruleToc': {
                'chapterList': 'class.catalog_ls@li@a',
                'chapterName': 'text',
                'chapterUrl': 'href',
              },
              'ruleContent': {'content': 'class.con@html'},
            },
    );
    await _verifySelectorDownload(host, source, (req) async {
      final path = req.uri.path;
      req.response.headers.contentType = ContentType.html;
      req.response.write(switch (path) {
        '/s/1.html' =>
          '''<div class="v-list-item"><b class="v-title">其他</b></div>
          <div class="v-list-item" onclick="newWebView('/book', '', '')"><b class="v-title">春秋</b>
          <span class="v-author">甲</span><p class="v-intro">故事简介</p></div>''',
        '/book' =>
          '<div class="sumchapter"><a href="/toc">目录</a></div><span class="chapter-entrance">第二章</span>',
        '/toc' =>
          '<ul class="catalog_ls"><li><a href="/first">第一章</a></li><li><a href="/second">第二章</a></li></ul>',
        '/first' || '/second' =>
          '<div class="con"><p>${path == '/first' ? '第一章' : '第二章'}正文</p><p>末段</p></div>',
        _ => '',
      });
      await req.response.close();
    });
  });

  testWidgets('a meta read_url opens the original XPath index and its chapter scripts', (
    _,
  ) async {
    const host = 'www.ymxxs.com';
    final source = parseBookSourceRecord(
      Platform.isWindows
          ? _originalRule(host, 'read_url')
          : {
              'bookSourceName': '元数据目录',
              'bookSourceUrl': 'https://$host',
              'searchUrl': '/search.htm?keyword={{key}}',
              'ruleSearch': {
                'bookList': 'class.lastest@tag.li!0',
                'name': 'class.n2@tag.a@text',
                'bookUrl': 'class.n2@tag.a@href',
              },
              'ruleBookInfo': {
                'init': 'meta',
                'name': '[property="og:novel:book_name"]@content',
                'intro': '[property="og:description"]@content',
                'tocUrl': '[property="og:novel:read_url"]@content',
              },
              'ruleToc': {
                'chapterList':
                    '+//ul[@class="mulu"]/li[@class="col1 volumn"][2]/following-sibling::li/a',
                'chapterName': 'text',
                'chapterUrl': 'href',
                'updateTime': 'text@js:java.put("tt",result);result=null',
              },
              'ruleContent': {
                'content':
                    'class.content@textNodes@js:result.split(java.get("tt"))[1].toUpperCase()',
              },
            },
    );
    await _verifySelectorDownload(host, source, (req) async {
      final path = req.uri.path;
      req.response.headers.contentType = ContentType.html;
      req.response.write(switch (path) {
        '/search.htm' =>
          '<ul class="lastest"><li>书名</li><li><div class="n2"><a href="/book">春秋</a></div><div class="a2"><a>甲</a></div></li></ul>',
        '/book' =>
          '<meta charset="utf-8"><meta property="og:novel:book_name" content="春秋">'
              '<meta property="og:description" content="故事简介"><meta property="og:novel:read_url" content="/toc">',
        '/toc' =>
          '<ul class="mulu"><li class="col1 volumn">最新</li><li><a href="/latest">第二章</a></li>'
              '<li class="col1 volumn">全部</li><li><a href="/first">第一章</a></li><li><a href="/second">第二章</a></li></ul>',
        '/first' || '/second' =>
          '<div class="content">${path == '/first' ? '第一章甲' : '第二章乙'}正文end</div>',
        _ => '',
      });
      await req.response.close();
    }, expectedBody: (title) => title == '第一章' ? '甲正文END' : '乙正文END');
  });
}

Future<void> _verifySelectorDownload(
  String host,
  BookSource source,
  Future<void> Function(HttpRequest) respond, {
  String Function(String title)? expectedBody,
  int retryCount = 0,
}) async {
  String expected(String title) =>
      expectedBody?.call(title) ?? '$title正文\n\n末段';
  final temp = await VerifiedTempDirectory.create('legado-selectors-');
  final token = CancellationToken();
  try {
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (site) async {
          final app = AppServices.scoped(temp.directory, AppDatabase.memory());
          try {
            await app.settings.load();
            await app.supervision.load();
            final repo = app.books;
            await repo.importSources([source]);
            final entry = (await repo.sourceEntry(BookKind.text, source.id))!;
            await repo.setSourcesEnabled(
              BookKind.text,
              {source.id},
              true,
              reviewed: [entry],
            );
            final errors = <String>[];
            final hits = await repo.find(
              BookKind.text,
              '春秋',
              token,
              sourceId: source.id,
              onSourceFailure: (_, e) => errors.add(e.toString()),
            );
            expect(hits.books, hasLength(1), reason: errors.join(', '));
            final book = await repo.details(hits.books.single, token);
            expect(book.description, '故事简介');
            final chapters = await repo.chapters(book, token);
            expect(chapters.map((c) => c.title), ['第一章', '第二章']);
            expect(chapters.map((c) => c.uri.path), ['/first', '/second']);
            final task = app.bookDownloads.start(
              book,
              chapters,
              BookDownloadPlan(
                1,
                2,
                false,
                fullBook: true,
                retryCount: retryCount,
              ),
            );
            await task.done;
            expect(
              task.status,
              BookDownloadStatus.completed,
              reason: task.error,
            );
            expect(
              task.savedChapterIds,
              containsAll(chapters.map((c) => c.id)),
            );
            final count = site.requests.length;
            for (final item in chapters) {
              final part = BookChapter.fromJson(item.toJson());
              final body = await repo.offlineText(
                Book.fromJson(book.toJson()),
                part,
                token,
              );
              expect(body.body, expected(item.title));
            }
            expect(site.requests, hasLength(count));
            expect(site.requests.where((u) => u.path == '/latest'), isEmpty);
          } finally {
            await app.close();
          }
        },
        host: host,
        respond: respond,
      ),
      _LocalNetwork(),
    );
  } finally {
    await temp.delete();
  }
}

void _scriptSelectors() {
  testWidgets(
    'setContent retains the chosen HTML group or response for regex and CSS',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '切换页面',
        'bookSourceUrl': 'https://catalog.fixture.example',
        'ruleContent': {
          'content': r'''@js:
          const selected = java.getElement('.a&&.b');
          const re = '##data-label="([^"]+)"##$1###';
          java.setContent(selected);
          const heading = java.getString('span.1@text') + java.getString(re);
          java.setContent('<i data-label="内层"></i>');
          const inner = java.getString(re);
          const other=org.jsoup.Jsoup.parse('<b data-label="文档"></b>');
          heading + inner + java.getString(re,other)''',
        },
      });
      final result = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input:
              '<span data-label="排除">其他</span><section class="b"><span>乙</span></section>'
              '<section class="a" data-label="甲"><span>首项</span></section>',
        ),
        CancellationToken(),
      );
      expect(result.content, '乙甲内层文档');
    },
  );

  testWidgets('getElement keeps the full DOM selection for scripted catalogs', (
    _,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '分组目录',
      'bookSourceUrl': 'https://catalog.fixture.example',
      'ruleToc': {
        'chapterList': r'''@js:
          java.setContent(result, baseUrl);
          const chapters = java.getElement("@@id.content@children!0");
          if (chapters.length !== 2 || chapters.attr("href") !== "a") throw Error();
          chapters.toArray()''',
        'chapterName': 'text',
        'chapterUrl': 'href',
      },
      'ruleContent': {'content': 'p@text'},
    });
    final page = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.toc,
        input:
            '<div id="content"><b>目录</b><a href="a">一</a><a href="b">二</a></div>',
      ),
      CancellationToken(),
    );
    expect(page.chapters.map((e) => e.uri.path), ['/a', '/b']);
    expect(page.chapters.map((e) => e.title), ['一', '二']);
  });

  testWidgets(
    'getElement retains JSON shape and getString keeps full chapter text',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '原文',
        'bookSourceUrl': 'https://catalog.fixture.example',
        'ruleContent': {
          'content': r'''@js:
          const single = java.getElement("$.book.docs");
          const titles = java.getElement("@json:$.book.docs[*].title");
          const authors = Array.from(java.getElement("$.book.contributors"));
          if (single.size() !== 1 || titles.get(0) !== "序" || authors.length !== 2 ||
              java.getElement("$.book.meta").id !== 4 ||
              java.getElement("$.missing") !== null ||
              java.getElement("$.book.docs[0].title") !== "序") throw Error();
          if (java.getString("$.raw", false) !== "&amp;" ||
              java.getString("$.raw") !== "&" ||
              java.getElement("$.raw") !== "&amp;") throw Error();
          authors.map(a=>a.name).join('，') + java.getString("$.chapter",false)''',
        },
      });
      final body = '春' * 5500 + '完';
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input: jsonEncode({
            'book': {
              'docs': [
                {'title': '序'},
              ],
              'meta': {'id': 4},
              'contributors': [
                {'name': '甲'},
                {'name': '乙'},
              ],
            },
            'raw': '&amp;',
            'chapter': body,
          }),
        ),
        CancellationToken(),
      );
      expect(page.content, '甲，乙$body');
    },
  );

  testWidgets(
    'script URL lists resolve against the page and reject other sites',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '链接',
        'bookSourceUrl': 'https://catalog.fixture.example',
        'ruleContent': {
          'content': r'''@js:
          const links = java.getStringList("a@href",null,true);
          const labels = java.getStringList("a@text##甲\\n乙##合并");
          const first = java.getString("a@href", null, true);
          [first, links.size(), links.last(), labels.join('/')].join('|')''',
        },
      });
      Future<LegadoPage> read(String href) => runLegadoJob(
        LegadoJob(
          source,
          source.endpoint.resolve('/book/start'),
          LegadoOperation.content,
          input:
              '<a href="one">甲</a><a href="./one">乙</a><a href="$href">丙</a>',
        ),
        CancellationToken(),
      );
      final page = await read('../two');
      expect(
        page.content,
        'https://catalog.fixture.example/book/one|2|https://catalog.fixture.example/two|甲/乙/丙',
      );
      await expectLater(
        read('https://else.example/two'),
        throwsFormatException,
      );
    },
  );
}

void _detailRequests() {
  testWidgets(
    'a catalog consumes its reviewed POST detail once and refresh always gets a fresh page',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-detail-');
      const host = 'catalogue.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '同页目录',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/s?q={{key}}',
        'ruleSearch': {
          'bookList': 'li',
          'name': 'a@text',
          'bookUrl': r'''a@href##$##,{"method":"POST","body":"book=1"}''',
        },
        'ruleBookInfo': {
          'name': 'h1@text',
          'intro': 'p@html',
          'tocUrl': '#toc@href',
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': 'article@text'},
      });
      var posts = 0;
      final methods = <String>[];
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
                const kind = BookKind.text;
                final token = CancellationToken();
                await repo.importSources([source]);
                Future<void> enable() async => repo.setSourcesEnabled(
                  kind,
                  {source.id},
                  true,
                  reviewed: [(await repo.sourceEntry(kind, source.id))!],
                );
                await enable();
                final hit = (await repo.find(
                  kind,
                  '春秋',
                  token,
                  sourceId: source.id,
                )).books.single;
                final book = await repo.details(hit, token);
                expect(book.description, '第1次');
                expect(
                  (await repo.chapters(book, token)).single.uri.path,
                  '/read/1',
                );
                expect(methods, ['GET /s', 'POST /book']);
                expect(
                  (await repo.chapters(book, token)).single.uri.path,
                  '/read/2',
                );
                final again = await repo.details(hit, token);
                expect(again.description, '第3次');
                expect(
                  (await repo.chapters(
                    again,
                    token,
                    refresh: true,
                  )).single.uri.path,
                  '/read/4',
                );
                final other = await repo.details(hit, token);
                expect(
                  (await repo.chapters(
                    other,
                    CancellationToken(),
                  )).single.uri.path,
                  '/read/6',
                );
                final original = await repo.details(hit, token);
                expect(
                  (await repo.chapters(
                    Book.fromJson(original.toJson()),
                    token,
                  )).single.uri.path,
                  '/read/8',
                );
                final stale = await repo.details(hit, token);
                await repo.setSourcesEnabled(kind, {source.id}, false);
                await enable();
                expect(
                  (await repo.chapters(stale, token)).single.uri.path,
                  '/read/10',
                );
                final separate = await repo.details(hit, token);
                expect(
                  (await repo.chapters(separate, token)).single.uri.path,
                  '/from-catalog',
                );
                expect(posts, 11);
                expect(methods.last, 'GET /toc');
                final cancelled = CancellationToken();
                final abandoned = await repo.details(hit, cancelled);
                cancelled.cancel();
                await expectLater(
                  repo.chapters(abandoned, cancelled),
                  throwsA(isA<RequestCancelled>()),
                );
                expect(posts, 12);
                final before = methods.length;
                await repo.probe(
                  source,
                  '春秋',
                  token,
                  reviewedSearch: (await repo.sourceEntry(kind, source.id))!,
                );
                expect(methods.skip(before), [
                  'GET /s',
                  'POST /book',
                  'GET /read/13',
                ]);
                expect(
                  (await repo.sourceEntry(kind, source.id))!.health,
                  startsWith('可用'),
                );
              } finally {
                await app.close();
              }
            },
            respond: (req) async {
              final path = req.uri.path;
              methods.add('${req.method} $path');
              req.response.headers.contentType = ContentType.html;
              if (path == '/book') {
                posts++;
                await req.drain<void>();
                req.response.write(
                  '<h1>春秋</h1><p>第$posts次</p>'
                  '${posts == 11 ? '<a id="toc" href="/toc">其他目录</a>' : ''}'
                  '<li><a href="/read/$posts">第一章</a></li>',
                );
              } else if (path == '/s') {
                req.response.write('<li><a href="/book">春秋</a></li>');
              } else if (path == '/toc') {
                req.response.write('<li><a href="/from-catalog">另一章</a></li>');
              } else if (path.startsWith('/read/')) {
                req.response.write('<article>${'回放正文。' * 14}</article>');
              }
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
