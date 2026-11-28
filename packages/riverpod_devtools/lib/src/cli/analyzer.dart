import 'dart:convert';
import 'dart:io';
import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as path;

import '../builder/provider_metadata.dart';
import 'generator_naming.dart';
import 'simple_dependency_extractor.dart';

export 'generator_naming.dart' show GeneratorNaming;

class AnalysisResult {
  final bool success;
  final int providerCount;
  final int dependencyCount;
  final String outputPath;
  final String? error;

  AnalysisResult({
    required this.success,
    required this.providerCount,
    required this.dependencyCount,
    required this.outputPath,
    this.error,
  });
}

class RiverpodAnalyzer {
  static const String _outputFileName = 'riverpod_dependencies.json';

  Future<AnalysisResult> analyze() async {
    try {
      final currentDir = Directory.current;
      final libDir = Directory(path.join(currentDir.path, 'lib'));

      if (!await libDir.exists()) {
        return AnalysisResult(
          success: false,
          providerCount: 0,
          dependencyCount: 0,
          outputPath: '',
          error: 'lib/ directory not found. Run this command from your project root.',
        );
      }

      // Collect all .dart files in lib/
      final dartFiles = <File>[];
      await for (final entity in libDir.list(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          // Skip generated files
          if (!entity.path.endsWith('.g.dart') &&
              !entity.path.endsWith('.freezed.dart')) {
            dartFiles.add(entity);
          }
        }
      }

      // Analyze all files
      final naming = GeneratorNaming.forProject(currentDir.path);
      final allMetadata = <ProviderMetadata>[];
      for (final file in dartFiles) {
        allMetadata.addAll(
          _analyzeFile(
            file,
            _projectRelativePath(file.path, currentDir.path),
            naming,
          ),
        );
      }

      // Generate JSON
      final outputPath = path.join(libDir.path, _outputFileName);
      final jsonData = _generateJson(allMetadata);
      await File(outputPath).writeAsString(jsonData);

      final dependencyCount = allMetadata.fold<int>(
        0,
        (sum, metadata) => sum + metadata.dependencies.length,
      );

      return AnalysisResult(
        success: true,
        providerCount: allMetadata.length,
        dependencyCount: dependencyCount,
        outputPath: outputPath,
      );
    } catch (e) {
      return AnalysisResult(
        success: false,
        providerCount: 0,
        dependencyCount: 0,
        outputPath: '',
        error: e.toString(),
      );
    }
  }

  // The JSON must be reproducible across machines and checkout locations —
  // it lives in lib/ and is typically committed — so locations are recorded
  // relative to the project root, with `/` separators on every platform.
  String _projectRelativePath(String filePath, String projectRoot) {
    final relative = path.relative(filePath, from: projectRoot);
    return path.split(relative).join('/');
  }

  // Syntax-only parse, on purpose. [ProviderVisitor] and
  // [SimpleDependencyExtractor] match purely on AST shape (provider patterns
  // in initializers, `ref.watch/read/listen` by name, `@riverpod` by
  // annotation name) and never touch resolved types or elements — so the
  // previous `AnalysisContextCollection` + `getResolvedUnit` pipeline paid
  // for full semantic resolution (of each file AND its transitive imports)
  // that was entirely unused. On provider-heavy apps that made
  // `dart run riverpod_devtools:analyze` take minutes; a plain parse is
  // proportional to file size only and produces the identical output.
  List<ProviderMetadata> _analyzeFile(
    File file,
    String relativePath,
    GeneratorNaming naming,
  ) {
    try {
      final result = parseFile(
        path: file.path,
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      );
      final visitor = ProviderVisitor(relativePath, naming: naming);
      result.unit.visitChildren(visitor);
      return visitor.providers;
    } catch (_) {
      // An unreadable or unparseable file skips only itself, matching the
      // old behavior where a file without a usable analysis result was
      // silently excluded from the metadata.
      return const [];
    }
  }

  String _generateJson(List<ProviderMetadata> allMetadata) {
    final jsonMap = {
      'providers': allMetadata.map((m) => m.toJson()).toList(),
      'generatedAt': DateTime.now().toIso8601String(),
      'version': '1.0.0',
    };

    return const JsonEncoder.withIndent('  ').convert(jsonMap);
  }

  Future<void> watch() async {
    // Initial analysis
    await analyze();

    final currentDir = Directory.current;
    final libDir = Directory(path.join(currentDir.path, 'lib'));

    if (!await libDir.exists()) {
      // ignore: avoid_print
      print('lib/ directory not found');
      return;
    }

    // Watch for changes
    await for (final event in libDir.watch(recursive: true)) {
      if (event.path.endsWith('.dart') &&
          !event.path.endsWith('.g.dart') &&
          !event.path.endsWith('.freezed.dart')) {
        // ignore: avoid_print
        print('\n🔄 File changed: ${path.basename(event.path)}');
        final result = await analyze();
        if (result.success) {
          // ignore: avoid_print
          print('✅ Re-analysis complete (${result.providerCount} providers)');
        }
      }
    }
  }
}

/// Walks a compilation unit collecting [ProviderMetadata] for every provider
/// declaration it recognizes. Purely syntactic by design: it matches AST
/// shape and names only, never resolved types or elements, which is what
/// lets [RiverpodAnalyzer] run on a plain [parseFile] unit (no analysis
/// context, no SDK resolution) and stay fast on large projects. Public
/// (rather than the usual analyzer-private helper) so tests can drive it
/// directly off a `parseString()` unit, the same way
/// [SimpleDependencyExtractor] is tested.
class ProviderVisitor extends RecursiveAstVisitor<void> {
  final String filePath;
  final GeneratorNaming naming;
  final List<ProviderMetadata> providers = [];

  ProviderVisitor(this.filePath, {this.naming = GeneratorNaming.v3});

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    for (final variable in node.variables.variables) {
      final initializer = variable.initializer;
      if (initializer == null) continue;

      // Check if this is a provider
      final providerType = _getProviderType(initializer);
      if (providerType != null) {
        final providerName = variable.name.lexeme;
        // Get lineInfo from the compilation unit
        final compilationUnit = node.thisOrAncestorOfType<CompilationUnit>();
        if (compilationUnit == null) continue;

        final lineInfo = compilationUnit.lineInfo;

        final dependencies = SimpleDependencyExtractor.extractDependencies(
          initializer,
          filePath,
          lineInfo,
        );

        final location = lineInfo.getLocation(variable.offset);
        providers.add(ProviderMetadata(
          name: providerName,
          providerType: providerType,
          dependencies: dependencies,
          location: SourceLocation(
            file: filePath,
            line: location.lineNumber,
            column: location.columnNumber,
          ),
        ));
      }
    }

    super.visitTopLevelVariableDeclaration(node);
  }

  // `@riverpod` code generation (riverpod_generator) never declares a
  // top-level `final xProvider = ...` in the *source* file — the generated
  // variable lives in the `.g.dart` file, which is intentionally excluded
  // from analysis (it's derived, not authored). Without these two visitors,
  // every annotated provider/notifier is invisible to the analyzer, so its
  // generated name (`<lowerCamelCase(name)>Provider`, per riverpod_generator's
  // own convention) never appears in riverpod_dependencies.json — the runtime
  // provider then reports 'name_mismatch' even though nothing is misconfigured.
  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (_hasRiverpodAnnotation(node.metadata)) {
      _addAnnotatedProvider(
        offsetNode: node,
        name: naming.nameFor(
          node.name.lexeme,
          isFamily: _functionIsFamily(node),
          explicitName: _explicitName(node.metadata),
        ),
        providerType: _inferFunctionProviderType(node),
        dependencySource: node.functionExpression.body,
      );
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (_hasRiverpodAnnotation(node.metadata)) {
      final className = _classNameOf(node);
      if (className != null) {
        _addAnnotatedProvider(
          offsetNode: node,
          name: naming.nameFor(
            className,
            isFamily: _classIsFamily(node),
            explicitName: _explicitName(node.metadata),
          ),
          providerType: _inferClassProviderType(node),
          dependencySource: node,
        );
      }
    }
    super.visitClassDeclaration(node);
  }

  void _addAnnotatedProvider({
    required AstNode offsetNode,
    required String name,
    required String providerType,
    required AstNode dependencySource,
  }) {
    final compilationUnit = offsetNode.thisOrAncestorOfType<CompilationUnit>();
    if (compilationUnit == null) return;

    final lineInfo = compilationUnit.lineInfo;
    final dependencies = SimpleDependencyExtractor.extractDependencies(
      dependencySource,
      filePath,
      lineInfo,
    );

    final location = lineInfo.getLocation(offsetNode.offset);
    providers.add(ProviderMetadata(
      name: name,
      providerType: providerType,
      dependencies: dependencies,
      location: SourceLocation(
        file: filePath,
        line: location.lineNumber,
        column: location.columnNumber,
      ),
    ));
  }

  /// `@riverpod`/`@Riverpod(...)` — matched by name only (not the resolved
  /// element), same lightweight approach as the rest of this AST-only
  /// analyzer (no resolved imports, no build_runner dependency).
  bool _hasRiverpodAnnotation(NodeList<Annotation> metadata) {
    for (final annotation in metadata) {
      final name = annotation.name.name;
      if (name == 'riverpod' || name == 'Riverpod') return true;
    }
    return false;
  }

  /// `@Riverpod(name: 'x')` sets the generated name directly.
  String? _explicitName(NodeList<Annotation> metadata) {
    for (final annotation in metadata) {
      if (annotation.name.name != 'Riverpod') continue;
      for (final Object? arg in annotation.arguments?.arguments ?? const []) {
        final dynamic dynArg = arg;
        try {
          // A named argument is a NamedExpression before analyzer 14 and a
          // NamedArgument from 14 on, with different label and value getters.
          if (_argumentLabel(dynArg) != 'name') continue;
          final value = _argumentValue(dynArg);
          if (value is SimpleStringLiteral) return value.value;
        } catch (_) {
          // Unrecognized argument shape: fall back to the derived name.
        }
      }
    }
    return null;
  }

  String? _argumentLabel(dynamic arg) {
    try {
      // ignore: avoid_dynamic_calls
      return arg.name.label.name as String;
    } catch (_) {
      try {
        // ignore: avoid_dynamic_calls
        return arg.name.lexeme as String;
      } catch (_) {
        return null;
      }
    }
  }

  Object? _argumentValue(dynamic arg) {
    try {
      // ignore: avoid_dynamic_calls
      return arg.expression;
    } catch (_) {
      try {
        // ignore: avoid_dynamic_calls
        return arg.argumentExpression;
      } catch (_) {
        return null;
      }
    }
  }

  /// A function provider with parameters besides `ref` is a family.
  bool _functionIsFamily(FunctionDeclaration node) =>
      (node.functionExpression.parameters?.parameters.length ?? 0) > 1;

  /// A class provider whose `build` takes parameters is a family.
  bool _classIsFamily(ClassDeclaration node) {
    for (final member in _classMembersOf(node)) {
      if (member is MethodDeclaration && member.name.lexeme == 'build') {
        return (member.parameters?.parameters.isNotEmpty) ?? false;
      }
    }
    return false;
  }

  String _inferFunctionProviderType(FunctionDeclaration node) {
    final returnType = node.returnType?.toString() ?? '';
    if (returnType.startsWith('Stream')) return 'StreamProvider';
    if (returnType.startsWith('Future')) return 'FutureProvider';
    return 'Provider';
  }

  // `ClassDeclaration.name`/`.members` moved across analyzer versions — older
  // releases expose them directly, a newer one (tracking Dart's primary
  // constructors preview) nests them under `namePart.typeName` /
  // `body.members` instead. `analyzer`'s constraint here is deliberately wide
  // (`>=6.0.0 <15.0.0`), so resolve both shapes dynamically at runtime rather
  // than picking one statically, the same way observer.dart bridges Riverpod
  // API differences across versions.
  String? _classNameOf(ClassDeclaration node) {
    final dynamic dynNode = node;
    try {
      // ignore: avoid_dynamic_calls
      return dynNode.name.lexeme as String;
    } catch (_) {
      try {
        // ignore: avoid_dynamic_calls
        return dynNode.namePart.typeName.lexeme as String;
      } catch (_) {
        return null;
      }
    }
  }

  Iterable<dynamic> _classMembersOf(ClassDeclaration node) {
    final dynamic dynNode = node;
    try {
      // ignore: avoid_dynamic_calls
      return dynNode.members as Iterable<dynamic>;
    } catch (_) {
      try {
        // ignore: avoid_dynamic_calls
        return dynNode.body.members as Iterable<dynamic>;
      } catch (_) {
        return const [];
      }
    }
  }

  String _inferClassProviderType(ClassDeclaration node) {
    for (final member in _classMembersOf(node)) {
      if (member is MethodDeclaration && member.name.lexeme == 'build') {
        final returnType = member.returnType?.toString() ?? '';
        if (returnType.startsWith('Stream')) return 'StreamNotifierProvider';
        if (returnType.startsWith('Future')) return 'AsyncNotifierProvider';
      }
    }
    return 'NotifierProvider';
  }

  String? _getProviderType(Expression expression) {
    final type = expression.toString();
    
    // Map of provider type patterns (order matters for specificity)
    const providerPatterns = [
      'StateNotifierProvider',
      'AsyncNotifierProvider',
      'ChangeNotifierProvider',
      'StateProvider',
      'FutureProvider',
      'StreamProvider',
      'NotifierProvider',
      'Provider',
    ];
    
    for (final pattern in providerPatterns) {
      if (type.contains(pattern)) {
        return pattern;
      }
    }
    return null;
  }
}
