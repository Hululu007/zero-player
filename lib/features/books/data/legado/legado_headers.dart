part of 'legado_client.dart';

extension LegadoPublicHeaders on LegadoBookClient {
  // Keep requests for covers on media hosts and independent chapter sites
  // outside the header scope. A separate search must have its own approval.
  Future<Map<String, String>> publicHeaders(
    BookSource site,
    Uri target,
    CancellationToken token, {
    LegadoSearchSession? search,
  }) async {
    final spec = site.legado;
    if (site.kind != BookKind.text ||
        spec == null ||
        target.origin != site.endpoint.origin) {
      return const {};
    }
    final defaults = legadoHeaders(spec.headers, site.endpoint);
    if (spec.headerScript.isEmpty) return defaults;
    final owner = search?.source ?? site;
    void check() {
      token.check();
      final alternate = !identical(site, owner);
      if (allowPage?.call(owner, alternate ? owner.endpoint : target) != true) {
        throw const FormatException('请在书源管理中确认请求头脚本');
      }
      if (alternate) {
        final authorize = search?.authorize;
        if (authorize == null) throw const FormatException('请先确认搜索站点');
        authorize(site);
      }
    }

    check();
    // A header is optional. Do not use _run here. It can replay helper
    // requests and publish rule state. No page, book, query or cache is
    // supplied to this isolated source-level evaluation.
    Map<String, String> fields;
    try {
      final result = await runLegadoJob(
        LegadoJob(site, site.endpoint, LegadoOperation.sourceHeaders),
        token,
      );
      fields = result.headers;
    } on LegadoNeedsDocument {
      fields = const {};
    } on FormatException {
      fields = const {};
    }
    check();
    return {...defaults, ...fields};
  }
}
