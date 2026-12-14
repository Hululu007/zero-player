part of 'publications_page.dart';

extension _PublicationAcquisitionFlow on _PublicationsPageState {
  bool get _canUseCloudLogin =>
      _publicationAvailable &&
      _module.cloudsEnabled &&
      !_module.policy.supervision.enabled &&
      !_module.policy.supervision.corrupted;

  Future<bool> _loginForShare(Uri link) async {
    if (!_canUseCloudLogin) return false;
    final access = _module.cloudAccess.value;
    final guard = _overlayGuard();
    void authorize() {
      access.check();
      if (!mounted ||
          !_publicationAvailable ||
          _module.policy.supervision.enabled ||
          _module.policy.supervision.corrupted) {
        throw const RequestCancelled();
      }
      _module.requireCloudAccess('网盘账号管理');
    }

    final added = await showCloudDriveAccounts(
      context,
      _module.cloudAccounts,
      authorize,
      _module.cloudPrelogin,
      target: PublicationShareProvider.of(link),
      wrap: (child) => guard(
        ListenableBuilder(
          listenable: _module.cloudAccess,
          builder: (context, _) {
            if (!access.isCancelled) return child;
            final route = ModalRoute.of(context);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (route != null && route.isActive) {
                route.navigator?.removeRoute(route);
              }
            });
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    if (!mounted || added != true) return false;
    authorize();
    return true;
  }

  Future<void> _buy(
    PublicationEdition edition,
    PublicationFormat format, {
    List<PublicationEdition> alternatives = const [],
  }) async {
    final local = _localEdition(edition, format);
    if (local != null) {
      await _read(local);
      return;
    }
    final task = await _module.workflow.acquireFromCatalog(
      edition,
      format,
      _selectSourceFile,
      alternatives: alternatives,
    );
    if (task != null) _taskAdded();
  }

  Future<void> _openResource(
    PublicationEdition book,
    PublicationResource resource,
    bool external, {
    List<PublicationResource>? options,
  }) async {
    final text = '${book.title} ${book.author} ${resource.link.host}';
    _module.library.requireImport(text);
    validatePublicationAddress(resource.link);
    if (resource.link.scheme != 'https' ||
        resource.link.port != 443 ||
        !await _module.discovery.isEnabled(resource.source)) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
    if (!mounted || !widget.visible) return;
    if (resource.lookupRequired && !external) {
      await _openCatalogueResources(book, resource);
      return;
    }
    final format = resource.format;
    if (resource.source == kgbookSource &&
        format != null &&
        resource.link == book.page &&
        kgbookBookNumber(resource.link) != null &&
        kgbookEditionId(resource.link) == book.id) {
      final candidate = AcquisitionCandidate(
        source: resource.source,
        link: resource.link,
        page: resource.link,
        format: format,
      );
      await _buy(book.withCandidates([candidate]), format);
      return;
    }
    if (external) {
      await _openPublishedLink(resource, text);
      return;
    }
    try {
      await _downloadResource(book, resource);
    } catch (error) {
      if (!mounted ||
          !widget.visible ||
          error is RequestCancelled ||
          (error is PublicationFailure &&
              error.problem == PublicationProblem.blocked)) {
        rethrow;
      }
      final alternatives = {
        for (final item in options ?? book.resources)
          if (!item.lookupRequired) item.link: item,
      }.values.toList();
      final selected = await choosePublicationValue(
        context,
        _message(error),
        alternatives,
        (item) => '打开${item.label}',
        confirmSingle: true,
      );
      if (mounted && selected != null) {
        await _openPublishedLink(
          selected,
          '${book.title} ${book.author} ${selected.link.host}',
        );
      }
    }
  }

  PublicationSource? _enabledWebsiteSource(String id) => _sources
      .where((item) => item.source.id == id && item.enabled && !item.paused)
      .firstOrNull
      ?.source;

  PublicationWebsiteTarget? _websiteTask(AcquisitionTask task) =>
      PublicationWebsiteTarget.forTask(
        _enabledWebsiteSource(task.candidate.source),
        task,
      );

  Uri? _kgbookBrowserPage(AcquisitionTask task) {
    final candidate = task.candidate;
    final page = candidate.page;
    if (task.state != AcquisitionState.failed ||
        !const {
          PublicationProblem.emptyResponse,
          PublicationProblem.timeout,
          PublicationProblem.network,
          PublicationProblem.invalid,
          PublicationProblem.challenge,
          PublicationProblem.guestLimit,
        }.contains(task.problem) ||
        candidate.source != kgbookSource ||
        candidate.fileId != null ||
        page == null ||
        candidate.link != page ||
        kgbookBookNumber(page) == null ||
        kgbookEditionId(page) != task.edition.id) {
      return null;
    }
    return page;
  }

  Future<void> _website(PublicationWebsiteTarget target) async {
    if (!_publicationAvailable || !widget.visible || !_resumed) return;
    final downloaded = await showPublicationWebsite(
      context,
      _module.websites,
      target,
      _module.workflow.downloadFromWebsite,
      wrap: _overlayGuard(),
    );
    if (_publicationAvailable && downloaded) _openTab(2);
  }

  Future<void> _openCatalogueResources(
    PublicationEdition book,
    PublicationResource entry,
  ) async {
    final token = _shareInspection = CancellationToken();
    _updateAcquisition(() => _activeLabel = '正在查找《${book.title}》的下载入口');
    var heading = '选择下载入口';
    List<PublicationResource> options;
    try {
      options = await withPublicationRequestDeadline(
        token,
        const Duration(seconds: 28),
        (request) =>
            _module.workflow.loadCatalogueResources(book, entry, request),
      );
      token.check();
    } on RequestCancelled {
      rethrow;
    } on Exception catch (error) {
      if (error is PublicationFailure &&
          error.problem == PublicationProblem.blocked) {
        rethrow;
      }
      heading = _message(error);
      options = [
        PublicationResource(
          source: entry.source,
          link: entry.link,
          label: '原站详情',
        ),
      ];
    } finally {
      if (mounted && identical(_shareInspection, token)) {
        _updateAcquisition(() => _shareInspection = null);
      }
    }
    if (!mounted || !widget.visible) return;
    final selected = await choosePublicationValue(
      context,
      heading,
      options,
      (item) => switch (item) {
        PublicationResource(source: kgbookSource, format: _?) => item.label,
        PublicationResource(canListFiles: true) => '查看${item.label}文件',
        _ => '打开${item.label}',
      },
      confirmSingle: true,
    );
    if (selected != null && mounted && widget.visible) {
      await _openResource(
        book,
        selected,
        !selected.canListFiles,
        options: options,
      );
    }
  }

  Future<void> _downloadResource(
    PublicationEdition book,
    PublicationResource resource,
  ) async {
    var code = resource.code;
    final files = await _inspectShare(
      resource.link,
      (supplied, token) => _module.workflow.inspectCatalogueResource(
        book,
        resource,
        supplied,
        token,
      ),
      code,
      (newCode) => code = newCode,
    );
    if (!mounted || files == null) return;
    final file = await choosePublicationShareFile(context, files);
    if (!mounted || file == null) return;
    final access = await choosePublicationDownloadAccess(
      context,
      resource.link,
    );
    if (access == null || !mounted) return;
    final candidate = AcquisitionCandidate(
      source: resource.source,
      link: resource.link,
      format: file.format,
      page: book.page,
      bytes: file.bytes,
      fileId: file.id,
      sharedFileName: file.name,
      publishedAccess: (
        link: resource.link,
        code: resource.code,
        zipPassword: null,
        pdfPassword: null,
        needsConfirmation: false,
      ),
    );
    await _module.workflow.add(
      book.withCandidates([candidate]),
      file.format,
      shareCode: code,
      baiduAccessToken: access.token,
    );
    _taskAdded();
  }

  Future<void> _openPublishedLink(
    PublicationResource resource,
    String text,
  ) async {
    validatePublicationAddress(resource.link);
    _module.discovery.http.authorize(resource.link);
    if (resource.link.scheme != 'https' ||
        resource.link.port != 443 ||
        !await _module.discovery.isEnabled(resource.source)) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
    if (!mounted) return;
    if (isBaiduPublicationShare(resource.link)) {
      await showBaiduPublicationShare(context, resource.link, resource.code, (
        url,
      ) async {
        if (!await _module.discovery.isEnabled(resource.source) || !mounted) {
          return;
        }
        _module.library.requireImport(text);
        if (url == null) {
          await _importLocal();
          return;
        }
        _module.discovery.http.authorize(url);
        if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
          _notice('无法打开百度网盘分享页');
        }
      });
      return;
    }
    final code = resource.code;
    final query = resource.link.queryParameters;
    if (code != null && query['pwd'] != code && query['p'] != code) {
      final action = await choosePublicationValue(
        context,
        resource.label,
        const ['复制提取码并打开', '在系统浏览器打开'],
        (value) => value,
      );
      if (action == null || !mounted) return;
      _module.library.requireImport(text);
      if (!await _module.discovery.isEnabled(resource.source)) return;
      if (action == '复制提取码并打开') {
        await Clipboard.setData(ClipboardData(text: code));
      }
    }
    _module.library.requireImport(text);
    _module.discovery.http.authorize(resource.link);
    if (!await launchUrl(resource.link, mode: LaunchMode.externalApplication)) {
      _notice('无法打开系统浏览器');
    }
  }

  PublicationHolding? _localEdition(
    PublicationEdition edition,
    PublicationFormat format,
  ) => _holdings
      .where(
        (item) =>
            item.resident &&
            (item.format == format ||
                (format == PublicationFormat.azw && item.format.isKindle)) &&
            edition.confirmsSameEdition(item.edition),
      )
      .firstOrNull;

  Future<PublicationFileSelection?> _selectSourceFile(
    AcquisitionCandidate candidate,
  ) async {
    final access = candidate.publishedAccess;
    var code = access?.code;
    if (access?.needsConfirmation == true) {
      if (!mounted) return null;
      code = await publicationPrompt(context, '确认分享提取码', password: true);
      if (code == null) return null;
    }
    final files = await _inspectShare(
      candidate.link,
      (supplied, token) async {
        final files = await _module.workflow.inspectSourceShare(
          candidate,
          supplied,
          token,
        );
        return files.where(candidate.matchesSharedFile).toList(growable: false);
      },
      code,
      (next) => code = next,
    );
    if (!mounted || files == null) return null;
    final file = await choosePublicationShareFile(context, files);
    return file == null ? null : (file: file, code: code);
  }

  Future<void> _importLocal() async {
    _module.library.requireImport('');
    final revision = _publicationRevision;
    final digest = _module.workflow.android
        ? await _module.workflow.withAndroidDocument(
            (document) => _importSelectedDocument(document, revision),
          )
        : await _pickDesktopDocument(revision);
    if (!_publicationRequestCurrent(revision) || digest == null) return;
    _openTab(1);
    _notice('图书已入库');
  }

  Future<String?> _pickDesktopDocument(int revision) async {
    final item = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(
          label: '电子书、ZIP 和作品包',
          extensions: [
            for (final format in PublicationFormat.values) format.name,
            PublicationWorkFile.extension,
          ],
          mimeTypes: [
            for (final format in PublicationFormat.values) format.mimeType,
            'application/octet-stream',
          ],
        ),
      ],
    );
    if (item == null || !_publicationRequestCurrent(revision)) return null;
    return _importSelectedDocument(
      PublicationLocalDocument.external(File(item.path)),
      revision,
    );
  }

  Future<String?> _importSelectedDocument(
    PublicationLocalDocument document,
    int revision,
  ) async {
    if (!_publicationRequestCurrent(revision)) return null;
    if (PublicationWorkFile.hasExtension(document.name)) {
      return _restoreSelectedWork(document, revision);
    }
    PublicationZipEntry? entry;
    String? key;
    var retainArchive = false;
    if (PublicationFormat.fromName(document.name) == PublicationFormat.zip) {
      final entries = await PublicationZip.inspect(document.file);
      if (!_publicationRequestCurrent(revision)) return null;
      final selection = await _chooseEntry(entries, offerRetention: true);
      if (selection == null || !_publicationRequestCurrent(revision)) {
        return null;
      }
      entry = selection.entry;
      retainArchive = selection.retainArchive;
      if (entry.encrypted) {
        key = await _filePassword('ZIP 密码');
        if (key == null) return null;
      }
    }
    if (!_publicationRequestCurrent(revision)) return null;
    return _withPdfPassword(
      (password) => _module.workflow.importDocument(
        document,
        entry: entry,
        zipPassword: key,
        pdfPassword: password,
        retainArchive: retainArchive,
      ),
    );
  }

  Future<String?> _restoreSelectedWork(
    PublicationLocalDocument document,
    int revision,
  ) async {
    final backup = _module.output.backup;
    final work = await _module.workflow.previewWork(document, backup);
    if (!mounted || !_publicationRequestCurrent(revision)) return null;
    final wrap = _overlayGuard();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => wrap(
        AlertDialog(
          title: const Text('恢复出版作品'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(work.edition.title),
              Text(work.original.filename),
              Text(
                '${work.original.format.toUpperCase()} · ${publicationSize(work.original.bytes)}',
              ),
              if (work.archive case final archive?) ...[
                Text('ZIP 原包 ${archive.original.filename}'),
                Text('包内成员 ${archive.memberPath}'),
              ],
              if (work.creativeCopies > 0)
                Text('创意副本 ${work.creativeCopies} 份'),
              if (work.branches > 0)
                Text('${work.branches} 条分支 · ${work.revisions} 个历史版本'),
              if (work.alreadyInLibrary) const Text('书库已有此书目，可补齐原件和缺少的记录。'),
              if (work.archiveConflict) const Text('此书目已保留另一份 ZIP 原包。'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: work.archiveConflict
                  ? null
                  : () => Navigator.pop(dialog, true),
              child: const Text('恢复作品'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !_publicationRequestCurrent(revision)) return null;
    final key = work.archive?.encrypted == true
        ? await _filePassword('ZIP 密码')
        : null;
    if ((work.archive?.encrypted == true && key == null) ||
        !_publicationRequestCurrent(revision)) {
      return null;
    }
    return _withPdfPassword(
      (password) => _module.workflow.restoreWork(
        work,
        backup,
        pdfPassword: password,
        zipPassword: key,
      ),
    );
  }

  Future<PublicationZipSelection?> _chooseEntry(
    List<PublicationZipEntry> items, {
    bool offerRetention = false,
  }) => _publicationAvailable
      ? choosePublicationZipEntry(
          context,
          items,
          _module.library.policy.textAllowed,
          wrap: _overlayGuard(),
          offerRetention: offerRetention,
        )
      : Future.value();

  Future<String?> _filePassword(String title) => _publicationAvailable
      ? publicationPrompt(context, title, password: true, wrap: _overlayGuard())
      : Future.value();

  Future<void> _share({AcquisitionTask? replacing}) async {
    _module.library.requireImport('');
    final raw = await publicationPrompt(
      context,
      '粘贴图书分享文本',
      multiline: true,
      limit: 16384,
    );
    if (!mounted || raw == null) return;
    final selected = await choosePublicationValue(
      context,
      '选择领取链接',
      publicationShareInputs(raw),
      (item) => '${item.link.host}${item.link.path}',
    );
    if (!mounted || selected == null) return;
    var code = selected.code;
    if (selected.needsConfirmation) {
      code = await publicationPrompt(context, '确认分享提取码', password: true);
      if (code == null) return;
    }
    final files = await _inspectShare(
      selected.link,
      (code, token) => _module.shares.inspect(selected.link, code, token),
      code,
      (newCode) => code = newCode,
    );
    if (!mounted || files == null) return;
    final options = replacing == null
        ? files
        : files
              .where((file) => file.format == replacing.candidate.format)
              .toList();
    if (options.isEmpty) {
      _notice(
        replacing == null
            ? '分享中没有可下载的电子书'
            : '分享中没有 ${replacing.candidate.format.label} 文件',
      );
      return;
    }
    final file = await choosePublicationShareFile(context, options);
    if (!mounted || file == null) return;
    final access = await choosePublicationDownloadAccess(
      context,
      selected.link,
    );
    if (access == null || !mounted) return;
    final pdf = file.format == PublicationFormat.zip
        ? null
        : selected.pdfPassword;
    final String task;
    if (replacing == null) {
      task = await _module.workflow.addSharedFile(
        selected.link,
        file,
        code: code,
        baiduAccessToken: access.token,
        pdfPassword: pdf,
      );
      if (mounted) _openTab(2);
    } else {
      task = replacing.id;
      await _module.workflow.replaceTaskCandidate(
        replacing,
        AcquisitionCandidate(
          source: 'manual',
          link: selected.link,
          page: selected.link,
          format: file.format,
          fileId: file.id,
          bytes: file.bytes,
          sharedFileName: file.name,
        ),
        code: code,
        baiduAccessToken: access.token,
        pdfPassword: pdf,
      );
      _passwords.remove(task);
    }
    if (mounted &&
        file.format == PublicationFormat.zip &&
        (selected.zipPassword != null || selected.pdfPassword != null)) {
      _passwords[task] = (zip: selected.zipPassword, pdf: selected.pdfPassword);
    }
  }

  Future<List<PublicationSharedFile>?> _inspectShare(
    Uri link,
    Future<List<PublicationSharedFile>> Function(String?, CancellationToken)
    inspect,
    String? code,
    ValueChanged<String> onCode,
  ) async {
    var supplied = code;
    var prompted = false;
    while (mounted) {
      final token = _shareInspection = CancellationToken();
      _updateAcquisition(() => _activeLabel = '正在读取 ${link.host} 的分享文件');
      try {
        final files = await withPublicationRequestDeadline(
          token,
          const Duration(seconds: 32),
          (request) => inspect(supplied, request),
        );
        token.check();
        if (files.isEmpty) {
          throw const FormatException('分享中没有可导入的电子书或 ZIP');
        }
        final allowed = files
            .where((file) => _module.library.policy.textAllowed(file.name))
            .toList();
        if (allowed.isEmpty) {
          throw const PublicationFailure(PublicationProblem.blocked);
        }
        return allowed;
      } on PublicationFailure catch (error) {
        if (!mounted) rethrow;
        if (!prompted &&
            error.problem == PublicationProblem.login &&
            PublicationShareProvider.of(link) ==
                PublicationShareProvider.pan123 &&
            _canUseCloudLogin) {
          prompted = true;
          if (!await _loginForShare(link)) return null;
          token.check();
          continue;
        }
        if (error.problem != PublicationProblem.shareCode) {
          await showBaiduTokenGuideOnce(
            context,
            _module,
            link,
            error.problem,
            visible: () => widget.visible && _resumed,
          );
          rethrow;
        }
        supplied = await publicationPrompt(context, '输入分享提取码', password: true);
        if (supplied == null) return null;
        onCode(supplied);
      } finally {
        if (mounted && identical(_shareInspection, token)) {
          _updateAcquisition(() => _shareInspection = null);
        }
      }
    }
    return null;
  }

  Future<void> _finish(
    AcquisitionTask task, {
    bool retainArchive = false,
  }) async {
    final revision = _publicationRevision;
    final secrets = _passwords.remove(task.id);
    final published = task.candidate.publishedAccess;
    PublicationZipEntry? entry;
    String? key;
    if (task.candidate.format == PublicationFormat.zip) {
      final entries = await _module.workflow.downloadedEntries(task);
      if (!_publicationRequestCurrent(revision)) return;
      entry = (await _chooseEntry(entries))?.entry;
      if (entry == null || !_publicationRequestCurrent(revision)) return;
      if (entry.encrypted) {
        key =
            secrets?.zip ??
            (task.problem == PublicationProblem.zipPassword
                ? null
                : published?.zipPassword) ??
            await _filePassword('输入 ZIP 密码');
        if (key == null) return;
      }
    }
    Future<bool> finish(String? password) async {
      await _module.workflow.finish(
        task,
        entry: entry,
        zipPassword: key,
        pdfPassword: password,
        retainArchive: retainArchive,
      );
      final latest = await _module.store.task(task.id);
      if (latest?.result case final digest?) {
        await _saveToDirectory(digest, password);
      }
      return true;
    }

    final pdf =
        secrets?.pdf ??
        (task.problem == PublicationProblem.pdfPassword
            ? null
            : published?.pdfPassword);
    if (_publicationRequestCurrent(revision)) {
      await _withPdfPassword(finish, initial: pdf);
    }
  }

  Future<void> _saveToDirectory(String digest, String? password) async {
    try {
      await _module.output.autoSave(digest, password: password);
    } on Exception catch (error) {
      _notice('图书已入库。${_message(error)}');
    }
  }

  Future<void> _importRetained(AcquisitionTask task) async {
    final revision = _publicationRevision;
    final entries = await _module.workflow.downloadedEntries(task);
    if (!_publicationRequestCurrent(revision)) return;
    final entry = (await _chooseEntry(entries))?.entry;
    if (entry == null || !_publicationRequestCurrent(revision)) return;
    final key = entry.encrypted ? await _filePassword('输入 ZIP 密码') : null;
    if ((entry.encrypted && key == null) ||
        !_publicationRequestCurrent(revision)) {
      return;
    }
    final imported = await _withPdfPassword((password) async {
      final digest = await _module.workflow.importRetainedArchive(
        task,
        entry,
        zipPassword: key,
        pdfPassword: password,
      );
      await _saveToDirectory(digest, password);
      return digest;
    });
    if (imported != null) _notice('图书已入库');
  }

  Future<T?> _withPdfPassword<T>(
    Future<T> Function(String?) operation, {
    String? initial,
  }) async {
    var password = initial;
    final revision = _publicationRevision;
    while (_publicationRequestCurrent(revision)) {
      try {
        return await operation(password);
      } on PublicationFailure catch (error) {
        if (error.problem != PublicationProblem.pdfPassword || !mounted) {
          rethrow;
        }
        password = await _filePassword('输入 PDF 文档密码');
        if (password == null) return null;
      }
    }
    return null;
  }
}
