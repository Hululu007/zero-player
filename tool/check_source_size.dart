import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

/// The default audit keeps the strict 100-line refactoring threshold.
/// --project checks the repository's 350-line function limit. Both modes
/// check every Dart file and enforce the same 1,500-line file limit.
void main(List<String> args) {
  if (args.isNotEmpty && (args.length != 1 || args.single != '--project')) {
    stderr.writeln('Usage: dart run tool/check_source_size.dart [--project]');
    exitCode = 64;
    return;
  }
  final functionLimit = args.isEmpty ? 100 : 350;
  var failures = 0;
  for (final root in [
    'lib',
    'test',
    'integration_test',
    'tool',
    'test_support',
  ]) {
    for (final file in Directory(
      root,
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final parsed = parseFile(
        path: file.absolute.path,
        featureSet: FeatureSet.latestLanguageVersion(),
      );
      final lines = parsed.lineInfo.lineCount;
      if (lines > 1500) {
        stderr.writeln('${file.path}: $lines lines exceeds 1500');
        failures++;
      }
      parsed.unit.accept(
        _SizeVisitor(
          file.path,
          parsed.lineInfo,
          functionLimit,
          () => failures++,
        ),
      );
    }
  }
  final limits = 'files <= 1500 lines, functions <= $functionLimit lines';
  if (failures != 0) {
    stderr.writeln('$failures size violations ($limits).');
    exitCode = 1;
  } else {
    stdout.writeln('Source and function size limits passed ($limits).');
  }
}

final class _SizeVisitor extends RecursiveAstVisitor<void> {
  _SizeVisitor(this.path, this.lines, this.limit, this.fail);
  final String path;
  final LineInfo lines;
  final int limit;
  final void Function() fail;

  void check(AstNode node, String name) {
    final start = lines.getLocation(node.offset).lineNumber;
    final end = lines.getLocation(node.end).lineNumber;
    if (end - start + 1 > limit) {
      stderr.writeln(
        '$path:$start $name: ${end - start + 1} lines exceeds $limit',
      );
      fail();
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    check(node, node.name.lexeme);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    check(node, node.name.lexeme);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    check(node, 'constructor');
    super.visitConstructorDeclaration(node);
  }
}
