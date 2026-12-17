part of 'novel_legado_native_test.dart';

void _scriptCodecs() {
  testWidgets(
    'QuickJS byte conversions match legacy and modern Legado rules only after approval',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '字节转换',
        'searchUrl': '/search',
        'ruleContent': {
          'content': r'''@js:
          var text = '星河入梦 🌙';
          var key = '0123456789abcdef', iv='abcdef9876543210';
          var algo='AES/CBC/PKCS5Padding';
          var aes = java.createSymmetricCrypto(algo,java.strToBytes(key),java.strToBytes(iv));
          var encoded='/Fc7FmusKh5a+SHXVRUYFxLd9LOS+03K74MMqva3KLM=';
          var bytes=java.base64DecodeToByteArray(encoded);
          if(aes.decryptStr(bytes)!==text || aes.encryptBase64(java.strToBytes(text))!==encoded ||
            java.bytesToStr(java.aesBase64DecodeToByteArray(encoded,key,algo,iv))!==text ||
            java.bytesToStr(java.aesEncodeToBase64ByteArray(text,key,algo,iv))!==encoded ||
            java.aesDecodeArgsBase64Str(encoded,java.base64Encode(key),'CBC','PKCS5Padding',java.base64Encode(iv))!==text ||
            java.desEncodeToBase64String(text,'01234567','DES/ECB/PKCS5Padding','')!=='InEXTppq2mL3xW25uHcosashif2iURzL' ||
            java.tripleDESDecodeStr('KoP0GpHmoucWiTY6VbCNPD9DunVnRa8U',key+'ABCDEFGH','CBC','PKCS5Padding','abcdef98')!==text ||
            java.digestBase64Str(text,'SHA-256')!=='HmMFx3MbZyhiBQzItndOdFrBsBi+EQKWqJHd+IAT0PM=' ||
            java.HMacHex(text,'HmacMD5','fixture')!=='03a7387099557bc3c54e0d6e91c37bb1' ||
            java.HMacBase64(text,'HmacSHA256','fixture')!=='qMNgncxBzxjTms4xCbBKYy2opPAsAW0PNQ9hON9QWDI=') throw Error();
          var result='invalid';
          try { aes.decryptStr('malformed'); } catch(e) { result=aes.decryptStr(aes.encryptHex(text)); }
          result''',
        },
      });
      final job = LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.content,
        input: '<p>内容</p>',
      );
      final token = CancellationToken();
      await expectLater(runLegadoJob(job, token), throwsFormatException);
      final page = await runLegadoJob(job, token, allowRuleCipher: true);
      expect(page.content, '星河入梦 🌙');
    },
  );

  testWidgets(
    'reviewed source decodes search, chapter links and paginated text, then reopens offline',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-codec-');
      final token = CancellationToken();
      final requests = <String>[];
      final ids = <String>[];
      const origin = 'https://catalogue.fixture.example';
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final services = AppServices.scoped(
                temp.directory,
                AppDatabase.memory(),
              );
              try {
                await services.settings.load();
                await services.supervision.load();
                final repo = services.books;
                final source = parseBookSourceRecord({
                  'bookSourceName': '分页转换示例',
                  'bookSourceUrl': origin,
                  'searchUrl': r'''@js:
                var id=java.randomUUID();
                var value=java.ajax('/check?id='+id);
                value===id ? '/search' : '/invalid' ''',
                  'ruleSearch': {
                    'bookList': 'li',
                    'name':
                        r'''b@text@js:java.aesBase64DecodeToString(result,"0123456789abcdef","AES/CBC/PKCS5Padding","abcdef9876543210")''',
                    'bookUrl':
                        r'''a@data-ref@js:java.createSymmetricCrypto("AES/CBC/PKCS7Padding","0123456789abcdef","abcdef9876543210").decryptStr(result)''',
                  },
                  'ruleToc': {
                    'chapterList': 'li a',
                    'chapterName':
                        r'''text@js:java.aesBase64DecodeToString(result,"0123456789abcdef","AES/CBC/PKCS5Padding","abcdef9876543210")''',
                    'chapterUrl':
                        r'''data-ref@js:java.aesBase64DecodeToString(result,"0123456789abcdef","AES/CBC/PKCS5Padding","abcdef9876543210")''',
                  },
                  'ruleContent': {
                    'content':
                        r'''p@text<js>java.createSymmetricCrypto("aes/cbc/pkcs7padding","0123456789abcdef","abcdef9876543210").decryptStr(result)</js>''',
                    'nextContentUrl': 'a.next@href',
                  },
                });
                await repo.importSources([source]);
                final errors = <String>[];
                Future<BookSourceEntry> entry() async =>
                    (await repo.sourceEntry(BookKind.text, source.id))!;
                Future<List<Book>> search() async => (await repo.find(
                  BookKind.text,
                  '春秋',
                  token,
                  sourceId: source.id,
                  onSourceFailure: (_, e) => errors.add('$e'),
                )).books;
                await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
                expect((await entry()).rulesReviewed, isFalse);
                expect(await search(), isEmpty);
                expect(ids, hasLength(1));
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [await entry()],
                );
                expect((await entry()).rulesReviewed, isTrue);
                errors.clear();
                final hits = await search();
                expect(hits, hasLength(1), reason: '$requests $errors');
                expect(ids, hasLength(2));
                expect(ids.first, isNot(ids.last));
                final book = hits.single;
                expect(book.title, '春秋');
                expect(book.uri.path, '/book/1');
                final chapter = (await repo.chapters(book, token)).single;
                expect(chapter.title, '第一章');
                expect(chapter.uri.path, '/chapter/1');
                await repo.download(book, chapter, token);
                final before = requests.length;
                final offline = await repo.offlineText(book, chapter, token);
                expect(
                  offline.body?.replaceAll(RegExp(r'\s+'), ''),
                  '正文上半段正文下半段',
                );
                expect(requests, hasLength(before));
                expect(requests.where((p) => p.startsWith('/chapter/')), [
                  '/chapter/1',
                  '/chapter/1-2',
                ]);
              } finally {
                await services.close();
              }
            },
            respond: (request) async {
              final response = request.response;
              response.headers.contentType = ContentType.html;
              requests.add(request.uri.path);
              switch (request.uri.path) {
                case '/check':
                  ids.add(request.uri.queryParameters['id']!);
                  response.write(ids.last);
                case '/search':
                  response.write(
                    '<li><b>iTywQ5F3WmUG0OIKGTS2iw==</b><a data-ref="tFMYkqHoxupGX5A15ieH2A==">详情</a></li>',
                  );
                case '/book/1':
                  response.write(
                    '<li><a data-ref="Tf9V2YxEgg153FR+Ry1wsg==">3GuF2YgkBRBp0FZeH3mGEQ==</a></li>',
                  );
                case '/chapter/1':
                  response.write(
                    '<p>qDkd/2YnUSECGHdl1XOESA==</p><a class="next" href="/chapter/1-2">下一页</a>',
                  );
                case '/chapter/1-2':
                  response.write('<p>urGAdLnZBZUt6ScJvNpiFA==</p>');
                default:
                  response.statusCode = 404;
              }
              await response.close();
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
