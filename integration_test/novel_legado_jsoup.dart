part of 'novel_legado_native_test.dart';

void _legadoJsoup() {
  _legadoHtmlFields();
  _legadoMarkupDownload();
  testWidgets(
    'Jsoup grouped fields retain one complete body through search, navigation and offline download',
    (_) async {
      const host = 'joined.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '多节点替换',
        'bookSourceUrl': 'https://$host/',
        'searchUrl': '/find?q={{key}}',
        'ruleSearch': {
          'bookList': 'li',
          'name': r'h2@text##\s+',
          'bookUrl':
              r'''a@href@js:result==="/book" && {{@@span@text}}==="春\n秋" ? result : "/wrong"''',
        },
        'ruleBookInfo': {'intro': r'.intro@text##\s+'},
        'ruleToc': {
          'chapterList': 'ol li',
          'chapterName': r'i@text##\s+|(?mi)^VIP[:：]|(?<=第)\d+、',
          'chapterUrl': 'a@href',
          'nextTocUrl':
              r'''.pages@a@href@js:if(result.length>1)throw Error("duplicates");result''',
        },
        'ruleContent': {
          'content': r'''article@p@html##<p>页脚[\s\S]*?</p>\s*<p>链接</p>##@js:
          if(java.getStringList('article@p@html').size()!==1)throw Error('not grouped');
          result''',
        },
      });
      await _verifySelectorDownload(host, source, (req) async {
        final path = req.uri.path;
        req.response.headers.contentType = ContentType.html;
        req.response.write(switch (path) {
          '/find' =>
            '<li><h2>春<br>秋</h2><span>春</span><span>秋</span><a href="/book">书</a><a href="/latest">最新</a></li>',
          '/book' =>
            '<b class="intro">故事</b><b class="intro">简介</b><ol><li><a href="/first"><i>vIp：第１２、</i><i>一章</i></a></li></ol><nav class="pages"><a href="/more">2</a><a href="/more">下一页</a></nav>',
          '/more' =>
            '<ol><li><a href="/second"><i>第２、</i><i>二章</i></a></li></ol>',
          '/first' || '/second' =>
            '<article><p>${path == "/first" ? "第一章" : "第二章"}正文</p><p>页脚</p><p>链接</p><p>末段</p></article>',
          _ => 'unexpected',
        });
        await req.response.close();
      });
    },
  );

  testWidgets(
    'Jsoup and java.getString agree on normalized text and retain raw TextNodes',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '分段文字',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'ruleContent': {
          'content': r'''@js:
        const e=org.jsoup.Jsoup.parse(src).selectFirst("article");
        const parts=e.textNodes();
        if (parts.size()!==3 || parts.get(0).getWholeText()!=="甲  乙") throw Error("textNodes");
        if (e.wholeOwnText()!=="甲  乙\n丙戊" || e.wholeText()!=="甲  乙\n丙丁戊") throw Error("wholeText");
        [e.text(),e.ownText(),java.getString("article@text"),java.getString("article@textNodes").split("\n").join("/")].join("|")
      ''',
        },
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input: '<article>甲  乙<br>丙<b>丁</b>戊</article>',
        ),
        CancellationToken(),
      );
      expect(page.content, '甲 乙 丙丁戊|甲 乙 丙戊|甲 乙 丙丁戊|甲 乙/丙/戊');
    },
  );

  testWidgets(
    'JS replacement templates keep metacharacters in the chapter title as data',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '去重标题',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'ruleContent': {
          'content': r'''@js:
          result.replace(/^{{title}}/, '').replace(/^{{
            t=title.match(/[^/]+/)[0]; t.replace(/\./g,'\\.')
          }}/, '')''',
        },
      });
      const title = r'''a.b/';throw Error("title");//[x]''';
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          chapter: BookChapter(title, source.endpoint),
          input: '${title}a.b剩余内容',
        ),
        CancellationToken(),
      );
      expect(page.content, '剩余内容');
    },
  );

  testWidgets(
    'Jsoup uses CSS, retains node identity and only removes the requested index',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '页面选择',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'ruleContent': {
          'content': r'''@js:
        importClass(org.jsoup.Jsoup);
        const d=Jsoup.parse(src);
        const hits=d.select('section:has(> div > p:matchesOwn(正文)), p:matchesOwn(正文)');
        if(hits.size()!==3 || !hits.get(1).parents().contains(hits.first())) throw Error('parents');
        const cut=hits.remove(1);
        if(cut.text()!=='正文一'||hits.size()!==2||d.select('p').size()!==1) throw Error('remove');
        const b=d.body().select('b');
        b.html('<i>末段</i><script>unused()</scr'+'ipt>');
        if(d.select('script').size()!==0)throw Error('html');
        const words=d.select('a').eachText();
        const attrs=d.select('a').eachAttr('href');
        [d.title(),words.size(),words.get(0),String(attrs),hits.last().text(),b.text(),
          d.select('section, div').select('p').size(),java.getElements('p').size()].join('|')''',
        },
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input:
              '<title>阅读</title><a href="/one">甲</a><a href="/two"></a><a>乙</a>'
              '<section><div><p>正文一</p><p>正文二</p></div></section><b></b>',
        ),
        CancellationToken(),
      );
      expect(page.content, '阅读|2|甲|[/one, /two]|正文二|末段|1|2');
    },
  );

  testWidgets('Jsoup html exposes paragraph boundaries after script cleanup', (
    _,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '正文分段',
      'bookSourceUrl': 'https://catalogue.fixture.example',
      'ruleContent': {
        'content': r'''@js:
          const doc=org.jsoup.Jsoup.parse(src);
          doc.select('h3').remove();
          const section=doc.select('article');
          if (!doc.html().includes('\n   <p>题记</p>')) throw Error('document');
          if (!section.outerHtml().startsWith('<article>\n <p>题记</p>')) throw Error('outer');
          section.html().replace(/请收藏.*\n.*/, '')''',
      },
    });
    final chapter = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.content,
        input: '<article><p>题记</p><h3>标题</h3>请收藏本站<br>第一段<br>第二段</article>',
      ),
      CancellationToken(),
    );
    expect(chapter.content, '题记\n\n第一段\n\n第二段');
  });

  testWidgets(
    'Jsoup catalog subList clears a range of duplicates without losing later chapters',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '去重目录',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'ruleToc': {
          'chapterList': r'''@js:
          const rows=org.jsoup.Jsoup.parse(src).select('li a');
          rows.subList(1,3).clear();
          if(rows.size()!==2||String(rows).split('\n').length!==2)throw Error('range');
          rows''',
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
              '<ul><li><a href="/one">第一章</a></li><li><a href="/ad">重复</a></li>'
              '<li><a href="/other">重复</a></li><li><a href="/two">第二章</a></li></ul>',
        ),
        CancellationToken(),
      );
      expect(page.chapters.map((chapter) => chapter.uri.path), [
        '/one',
        '/two',
      ]);
    },
  );

  testWidgets(
    'the bundled Jsoup chapter rule preserves long paragraphs from search through offline reading',
    (_) async {
      const host = 'www.xbiquwx.la';
      final source = parseBookSourceRecord(
        Platform.isWindows
            ? _originalRule(host, '.parents().contains')
            : {
                'bookSourceName': '正文段落',
                'bookSourceUrl': 'https://$host',
                'searchUrl': '/modules/article/search.php?searchkey={{key}}',
                'ruleSearch': {
                  'bookList': 'tbody tr!0',
                  'name': 'a.0@text',
                  'bookUrl': 'a.0@href',
                },
                'ruleBookInfo': {'intro': '#intro@html'},
                'ruleToc': {
                  'chapterList': '#list dd a',
                  'chapterName': 'text',
                  'chapterUrl': 'href',
                },
                'ruleContent': {
                  'content': r'''@js:
           const d=org.jsoup.Jsoup.parse(result);
           d.select('header,footer').remove();
           const hits=d.select(':matchesOwn(。):has(br)');
           for(let i=1;i<hits.size();i++)if(hits.get(i).parents().contains(hits.first()))hits.remove(i--);
           String(hits.first())+'📑';''',
                },
              },
      );
      final part = '一阵清风吹过，树叶在阳光下轻轻晃动。' * 15;
      await _verifySelectorDownload(
        host,
        source,
        (req) async {
          final path = req.uri.path;
          req.response.headers.contentType = ContentType.html;
          req.response.write(switch (path) {
            '/modules/article/search.php' =>
              '<table><tr><td>表头</td></tr><tr><td><a href="/book">春秋</a></td><td><a href="/latest">第二章</a></td><td>甲</td><td>十万字</td><td>历史</td><td>完结</td></tr></table>',
            '/book' =>
              '<meta property="og:novel:book_name" content="春秋"><div id="intro">故事简介</div>'
                  '<dl id="list"><dd><a href="/first">第一章</a></dd><dd><a href="/second">第二章</a></dd></dl>',
            '/first' || '/second' =>
              '<header>页头</header><div id="content">${path == '/first' ? '甲' : '乙'}$part<br>末段。</div><footer>页脚</footer>',
            _ => 'unexpected',
          });
          await req.response.close();
        },
        expectedBody: (title) =>
            "${title == '第一章' ? '甲' : '乙'}$part\n\n末段。\n\n📑",
      );
    },
  );
}

void _legadoHtmlFields() {
  testWidgets(
    'HTML4 scalar values, raw JS reads and escaped paragraphs survive a paged offline download',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '实体字段',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/find?q={{key}}',
        'ruleSearch': {
          'bookList': r'$.results[*]',
          'name': r'$.name',
          'author': r'$.writer',
          'bookUrl': r'''$.url<js>
            book.name==='春秋' && book.author==='左丘明' ? result : '/incorrect'
          </js>''',
        },
        'ruleBookInfo': {
          'name': r'$.name',
          'author': r'$.writer',
          'tocUrl': r'$.menu',
        },
        'ruleToc': {
          'chapterList': r'$.list[*]',
          'chapterName': r'$.label',
          'chapterUrl': r'$.url',
        },
        'ruleContent': {
          'content': r'''@js:(()=>{
            if(java.getString("$.check",false) !== "A&amp;B" ||
               java.getString("$.check") !== "A&B") throw Error("entity boundary");
            return java.getString("$.body",false)
          })()''',
          'nextContentUrl': r'$.next',
          'replaceRegex': r'##页尾\s*续页',
        },
      });
      final requests = <Uri>[];
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          final token = CancellationToken();
          final hit = await _directHit(repo, source, token);
          expect(hit.title, '春秋');
          expect(hit.author, '左丘明');
          expect(hit.uri.queryParameters, {'book': '7', 'lang': 'zh'});
          final detail = await repo.details(hit, token);
          final saved = Book.fromJson(detail.toJson());
          expect(saved.alternateLabels, contains('春秋 作 者：左丘明'));
          expect(saved.alternateLabels, contains('春秋 左丘明 著'));
          final chapters = await repo.chapters(detail, token);
          expect(chapters.single.title, '第一章');
          expect(chapters.single.uri.queryParameters, {'id': '1', 'part': '1'});
          final task = app.bookDownloads.start(
            detail,
            chapters,
            const BookDownloadPlan(1, 1, false, fullBook: true, retryCount: 0),
          );
          await task.done;
          expect(
            task.status,
            BookDownloadStatus.completed,
            reason: '${task.error} $sent',
          );
          expect(
            requests
                .where((r) => r.path == '/menu')
                .map((r) => r.query)
                .toSet(),
            {'id=7&first=1'},
          );
          expect(requests.where((r) => r.path == '/read').map((r) => r.query), [
            'id=1&part=1',
            'id=1&part=2',
          ]);
          final before = sent.length;
          final offline = await repo.offlineText(saved, chapters.single, token);
          expect(offline.body, '春 秋\n\n甲&乙\n\n一二\n\n尾声。${'终。' * 42}');
          expect(sent, hasLength(before));
        },
        custom: (req, _) async {
          requests.add(req.uri);
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(switch (req.uri.path) {
              '/find' => {
                'results': [
                  {
                    'name': '春&#x79cb; 作 者：左丘明',
                    'writer': '作 者 左丘明 著',
                    'url': '/detail?book=7&amp;lang=zh',
                  },
                ],
              },
              '/detail' => {
                'name': '春秋 左丘明 著',
                'writer': '作者：左丘明',
                'menu': '/menu?id=7&amp;first=1',
              },
              '/menu' => {
                'list': [
                  {'label': '第&#x4e00;章', 'url': '/read?id=1&amp;part=1'},
                ],
              },
              '/read' when req.uri.queryParameters['part'] == '1' => {
                'check': 'A&amp;B',
                'body': r'春&nbsp;&nbsp;秋\r\n甲&amp;乙\n页尾',
                'next': '/read?id=1&part=2',
              },
              '/read' => {
                'check': 'A&amp;B',
                'body':
                    '<h4>续页</h4><dl><dd>一&zwj;二</dd></dl><hr>尾声。${'终。' * 42}',
              },
              _ => {},
            }),
          );
        },
      );
    },
  );
}

void _legadoMarkupDownload() {
  testWidgets(
    'all exposes inert source markup to rules, html and saved content exclude page code',
    (_) async {
      const host = 'markup.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '标记与样式',
        'bookSourceUrl': 'https://$host/',
        'searchUrl': '/find?q={{key}}',
        'ruleSearch': {
          'bookList': '.hit',
          'name': r'''script@all##<script>title="([^"]+)"</script>##$1###''',
          'bookUrl': 'a@href',
        },
        'ruleBookInfo': {'intro': '#intro@all'},
        'ruleToc': {
          'chapterList': 'ol li',
          'chapterName':
              r'''@js:java.getString("script@all", false).match(/chapter="([^"]+)"/)[1]''',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': r'''style@all&&#nr_content@all
@js:
const styles=java.getStringList("style@all");
const clean=java.getString("#nr_content@html",false);
const all=java.getString("#nr_content@all",false);
if (styles.size() !== 1 || !styles.first().includes("data-name") ||
    !result.includes("unused()") || clean.includes("unused()") ||
    !all.includes("unused()") || result.includes("隐藏")) throw Error("selection");
const label=result.match(/data-name="([^"]+)"/)[1];
clean.replace("章节名",label)''',
        },
      });
      final paths = <String>[];
      await _verifySelectorDownload(host, source, (req) async {
        final path = req.uri.path;
        paths.add(path);
        req.response.headers.contentType = ContentType.html;
        req.response.write(switch (path) {
          '/find' =>
            '<div class="hit"><script>title="春秋"</script><a href="/book">书目</a></div>',
          '/book' =>
            '''<div id="intro">故事简介<script src="/latest">unused()</script></div>
          <ol><li><script>chapter="第一章"</script><a href="/first">阅读</a></li>
          <li><script>chapter="第二章"</script><a href="/second">阅读</a></li></ol>''',
          '/first' || '/second' =>
            '''<style data-name="${path == '/first' ? '第一章' : '第二章'}">body{background:url(/latest)}</style>
          <article id="nr_content"><p>章节名正文</p><b hidden>隐藏</b>
          <script>fetch("/latest"); unused()</script><p>末段</p></article>''',
          _ => 'unexpected',
        });
        await req.response.close();
      });
      expect(
        paths.where(
          (p) => !const {'/find', '/book', '/first', '/second'}.contains(p),
        ),
        isEmpty,
      );
    },
  );
}
