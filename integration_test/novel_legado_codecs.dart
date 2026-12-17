part of 'novel_legado_native_test.dart';

void _scriptCodecs() {
  testWidgets(
    'legacy import scope converts raw JSON, signed bytes and typed search rows without host classes',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '旧规则',
        'searchUrl': '/query',
        'ruleSearch': {
          'bookList': r'''<js>
          var j = new JavaImporter();
          j.importPackage(Packages.java.lang, Packages.javax.crypto.spec,
              Packages.javax.crypto, Packages.java.util, Packages.android.util);
          with(j) {
            function unpack(data) {
              var cipher=Cipher.getInstance("AES/CBC/PKCS5Padding");
              var key=SecretKeySpec(String("0123456789abcdef").getBytes(),"AES");
              var iv=IvParameterSpec(String("abcdef9876543210").getBytes());
              var bytes=Base64.decode(String(data).getBytes(),2);
              cipher.init(Cipher.DECRYPT_MODE,key,iv);
              return String(cipher.doFinal(bytes));
            }
          }
          unpack(JSON.parse(result).data)
        </js>result''',
          'name': r'$.name',
          'author': '@js:result.name + "作者"',
          'bookUrl': r'$.id',
        },
        'ruleContent': {
          'content': r'''@js:
          var imports=new JavaImporter(Packages.java.lang,Packages.javax.crypto.spec,
              Packages.javax.crypto,Packages.java.util);
          if(Packages.java.lang.Runtime || Packages.java.io.File ||
             Packages.java.lang.Class || Packages.java.net || Packages.okhttp3) throw Error();
          with (imports) {
            function verify() {
              var word=String('星河入梦 🌙');
              var mac=Mac.getInstance('HmacSHA256');
              mac.init(SecretKeySpec(String('fixture').getBytes(),'HmacSHA256'));
              if(Base64.encodeToString(mac.doFinal(word.getBytes('UTF-8')),Base64.NO_WRAP)
                   !=='qMNgncxBzxjTms4xCbBKYy2opPAsAW0PNQ9hON9QWDI=') throw Error();
              var all=String('abcdef9876543210').getBytes().concat(
                Base64.getDecoder().decode('iTywQ5F3WmUG0OIKGTS2iw=='));
              var cipher=Cipher.getInstance('AES/CBC/PKCS5Padding');
              cipher.init(2,SecretKeySpec(String('0123456789abcdef').getBytes(),'AES'),
                 IvParameterSpec(Arrays.copyOfRange(all,0,16)));
              var title=String(cipher.doFinal(Arrays.copyOfRange(all,16,all.length)));
              var encoded=Cipher.getInstance('DES/ECB/PKCS5Padding');
              encoded.init(1,SecretKeySpec(String('01234567').getBytes(),'DES'));
              var text=Base64.encodeToString(encoded.doFinal(word.getBytes()),Base64.NO_WRAP);
              return title+text;
            }
          }
          verify()''',
        },
      });
      expect(source.legado!.usesJavaValues, isTrue);
      final token = CancellationToken();
      final job = LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input:
            '{"data":"vh8HkvmTMm5xF0Ojti1S2Mo5ALWZgksZsD9Xr1FaMxpPkMN7yq96HeurESU8n00S"}',
      );
      await expectLater(runLegadoJob(job, token), throwsFormatException);
      final books = (await runLegadoJob(
        job,
        token,
        allowRuleCipher: true,
      )).books;
      expect(books.single.title, '春秋');
      expect(books.single.uri.path, '/item');
      expect(books.single.author, '春秋作者');
      final chapter = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input: '<p>内容</p>',
        ),
        token,
        allowRuleCipher: true,
      );
      expect(chapter.content, '春秋InEXTppq2mL3xW25uHcosashif2iURzL');
    },
  );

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
      final samples = <String>[];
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
                var time = Date.now();
                var value = java.ajax('/check?id='+id+'&t='+time);
                var now = new Date();
                var args = [now.valueOf(),Math.random(),Math.random(),+new Date()];
                var sample = args.join(',');
                var echo = java.ajax('/echo?v='+encodeURIComponent(sample));
                value===id && args[1]!==args[2] && echo===sample && now instanceof Date &&
                  new Date(0).getTime()===0 && Date.parse(now.toISOString())===args[0] &&
                  Date.UTC(1970,0,1)===0 && typeof Date()==='string' ? '/search' : '/invalid' ''',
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
                expect(samples, hasLength(2));
                final points = samples.map((s) => s.split(',')).toList();
                for (final p in points) {
                  expect(p, hasLength(4));
                  expect(p.first, matches(r'^\d{13}$'));
                  expect(double.parse(p[1]), inInclusiveRange(0, 1));
                }
                expect(points.first[1], isNot(points.last[1]));
                expect(requests.where((s) => s == '/echo' || s == '/check'), [
                  '/check',
                  '/echo',
                  '/check',
                  '/echo',
                ]);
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
                  await Future<void>.delayed(const Duration(milliseconds: 15));
                  response.write(ids.last);
                case '/echo':
                  samples.add(request.uri.queryParameters['v']!);
                  response.write(samples.last);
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
