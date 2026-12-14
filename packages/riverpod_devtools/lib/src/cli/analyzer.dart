import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as path;

import '../builder/provider_metadata.dart';
import 'generator_naming.dart';
import 'provider_index.dart';
import 'setup_check.dart';
import 'workspace.dart';

export 'generator_naming.dart' show GeneratorNaming;

class AnalysisResult {
  final bool success;
  final int providerCount;
  final int dependencyCount;
  final String outputPath;
  final String? error;

  /// Provider names declared more than once, mapped to the files that
  /// declare them. The app only sees a provider's name at runtime, so it
  /// cannot tell these apart and shows no dependencies for them (#172).
  final Map<String, List<String>> duplicateNames;

  /// Names of the other pub workspace packages whose providers were
  /// included, because the project depends on them (#215).
  final List<String> workspacePackages;

  /// Hand-written providers whose runtime name will not match the JSON.
  final List<NamingProblem> namingProblems;

  /// Whether pubspec.yaml lists the JSON as an asset (null: unreadable).
  final bool? assetDeclared;

  /// Whether the code calls `loadFromAsset(` or `loadFromJson(`.
  final bool loadsData;

  AnalysisResult({
    required this.success,
    required this.providerCount,
    required this.dependencyCount,
    required this.outputPath,
    this.error,
    this.duplicateNames = const {},
    this.workspacePackages = const [],
    this.namingProblems = const [],
    this.assetDeclared,
    this.loadsData = true,
  });
}

/// Whether [existingJson] (a previous `riverpod_dependencies.json`) holds
/// exactly the dependency data of [metadata]: everything but `generatedAt`
/// matches. False when it is missing or unreadable.
bool sameDependencyData(String? existingJson, List<ProviderMetadata> metadata) {
  if (existingJson == null) return false;
  try {
    final existing = jsonDecode(existingJson);
    if (existing is! Map) return false;
    return jsonEncode({
          'providers': existing['providers'],
          'version': existing['version'],
        }) ==
        jsonEncode({
          'providers': [for (final m in metadata) m.toJson()],
          'version': RiverpodAnalyzer.formatVersion,
        });
  } catch (_) {
    return false;
  }
}

/// Names that more than one provider in [metadata] declares, mapped to the
/// files that declare them, in order.
Map<String, List<String>> duplicateProviderNames(
  List<ProviderMetadata> metadata,
) {
  final files = <String, List<String>>{};
  for (final m in metadata) {
    (files[m.name] ??= []).add(m.location.file);
  }
  return {
    for (final MapEntry(key: name, value: declaredIn) in files.entries)
      if (declaredIn.length > 1) name: declaredIn,
  };
}

class RiverpodAnalyzer {
  /// The file the analyzer writes, under `lib/`.
  static const String outputFileName = 'riverpod_dependencies.json';

  /// The dependency-JSON format version (not the package version).
  static const String formatVersion = '1.0.0';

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
          error: 'lib/ directory not found. Run this command from your project '
              'root (in a pub workspace, from the app package).',
        );
      }

      final (metadata: allMetadata, :packages, :namingProblems) =
          await collect(currentDir.path);

      // Generate JSON
      final outputPath = path.join(libDir.path, outputFileName);
      final outputFile = File(outputPath);
      final previous =
          await outputFile.exists() ? await outputFile.readAsString() : null;
      // Only `generatedAt` would change: leave the (usually committed) file
      // alone instead of producing a diff with no content change (#175).
      if (!sameDependencyData(previous, allMetadata)) {
        await outputFile.writeAsString(_generateJson(allMetadata));
      }

      final dependencyCount = allMetadata.fold<int>(
        0,
        (sum, metadata) => sum + metadata.dependencies.length,
      );

      return AnalysisResult(
        success: true,
        providerCount: allMetadata.length,
        dependencyCount: dependencyCount,
        outputPath: outputPath,
        duplicateNames: duplicateProviderNames(allMetadata),
        workspacePackages: [
          for (final package in packages.skip(1)) package.name ?? package.root,
        ],
        namingProblems: namingProblems,
        assetDeclared: declaresAsset(currentDir.path, 'lib/$outputFileName'),
        loadsData: loadsDependencyData([
          for (final package in packages)
            ...await _sourceFiles(package.root),
        ]),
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

  /// The providers and dependencies in [projectRoot]'s `lib/` and in the
  /// workspace packages it depends on: what [analyze] writes, without
  /// writing it. Locations are relative to [projectRoot].
  Future<
      ({
        List<ProviderMetadata> metadata,
        List<SourcePackage> packages,
        List<NamingProblem> namingProblems,
      })> collect(String projectRoot) async {
    final (:packages, :workspaceRoot) = packagesToAnalyze(projectRoot);

    // Resolved once every file is in: a notifier class or a static field
    // may be declared in another file (or workspace package) than the one
    // that uses it.
    final index = ProviderIndex();
    for (final package in packages) {
      // Each package's @riverpod names follow its own build.yaml.
      final naming = GeneratorNaming.forProject(
        package.root,
        workspaceRoot: workspaceRoot,
      );
      for (final file in await _sourceFiles(package.root)) {
        _analyzeFile(
          file,
          _projectRelativePath(file.path, projectRoot),
          naming,
          index,
        );
      }
    }
    return (
      metadata: index.resolve(),
      packages: packages,
      namingProblems: index.namingProblems(),
    );
  }

  /// The authored `.dart` files under [packageRoot]'s `lib/` (generated
  /// `.g.dart` / `.freezed.dart` files are skipped).
  Future<List<File>> _sourceFiles(String packageRoot) async {
    final libDir = Directory(path.join(packageRoot, 'lib'));
    if (!await libDir.exists()) return const [];
    return [
      await for (final entity in libDir.list(recursive: true))
        if (entity is File && _isSourceFile(entity.path)) entity,
    ];
  }

  static bool _isSourceFile(String filePath) =>
      filePath.endsWith('.dart') &&
      !filePath.endsWith('.g.dart') &&
      !filePath.endsWith('.freezed.dart');

  // The JSON must be reproducible across machines and checkout locations —
  // it lives in lib/ and is typically committed — so locations are recorded
  // relative to the project root, with `/` separators on every platform.
  // A file in another workspace package is relative too (`../core/lib/...`).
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
  void _analyzeFile(
    File file,
    String relativePath,
    GeneratorNaming naming,
    ProviderIndex index,
  ) {
    try {
      final result = parseFile(
        path: file.path,
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      );
      result.unit.visitChildren(
        ProviderVisitor(relativePath, naming: naming, index: index),
      );
    } catch (_) {
      // An unreadable or unparseable file skips only itself, matching the
      // old behavior where a file without a usable analysis result was
      // silently excluded from the metadata.
    }
  }

  String _generateJson(List<ProviderMetadata> allMetadata) {
    final jsonMap = {
      'providers': allMetadata.map((m) => m.toJson()).toList(),
      'generatedAt': DateTime.now().toIso8601String(),
      'version': formatVersion,
    };

    return const JsonEncoder.withIndent('  ').convert(jsonMap);
  }

  /// Re-analyzes on every source change. [analyzeFirst]: whether to run
  /// [analyze] once before watching (the CLI does it itself, to print the
  /// result).
  Future<void> watch({bool analyzeFirst = true}) async {
    if (analyzeFirst) await analyze();

    final currentDir = Directory.current;
    final libDir = Directory(path.join(currentDir.path, 'lib'));

    if (!await libDir.exists()) {
      // ignore: avoid_print
      print('lib/ directory not found');
      return;
    }

    // Watch the lib/ of every package analyze() reads, workspace packages
    // the project depends on included.
    final changes = StreamController<FileSystemEvent>();
    for (final package in packagesToAnalyze(currentDir.path).packages) {
      final dir = Directory(path.join(package.root, 'lib'));
      if (dir.existsSync()) {
        dir
            .watch(recursive: true)
            .listen(changes.add, onError: changes.addError);
      }
    }
    await for (final event in changes.stream) {
      if (_isSourceFile(event.path)) {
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

/// Walks a compilation unit collecting the provider declarations it
/// recognizes into a [ProviderIndex]. Purely syntactic by design: it matches
/// AST shape and names only, never resolved types or elements, which is what
/// lets [RiverpodAnalyzer] run on a plain [parseFile] unit (no analysis
/// context, no SDK resolution) and stay fast on large projects. Public
/// (rather than the usual analyzer-private helper) so tests can drive it
/// directly off a `parseString()` unit, the same way
/// [SimpleDependencyExtractor] is tested.
class ProviderVisitor extends RecursiveAstVisitor<void> {
  final String filePath;
  final GeneratorNaming naming;
  final ProviderIndex index;

  ProviderVisitor(
    this.filePath, {
    this.naming = GeneratorNaming.v3,
    ProviderIndex? index,
  }) : index = index ?? ProviderIndex();

  /// The providers collected so far, with their dependencies resolved.
  List<ProviderMetadata> get providers => index.resolve();

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    _addDeclaredProviders(node, node.variables);
    super.visitTopLevelVariableDeclaration(node);
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (node.isStatic) {
      _addDeclaredProviders(node, node.fields, isStatic: true);
    }
    super.visitFieldDeclaration(node);
  }

  void _addDeclaredProviders(
    AstNode node,
    VariableDeclarationList list, {
    bool isStatic = false,
  }) {
    final compilationUnit = node.thisOrAncestorOfType<CompilationUnit>();
    if (compilationUnit == null) return;

    for (final variable in list.variables) {
      final initializer = variable.initializer;
      if (initializer is! MethodInvocation) continue;
      final providerType = _getProviderType(initializer);
      if (providerType == null) continue;

      index.addProvider(PendingProvider(
        name: variable.name.lexeme,
        providerType: providerType,
        filePath: filePath,
        lineInfo: compilationUnit.lineInfo,
        offset: variable.offset,
        source: initializer,
        enclosingClass: isStatic ? _enclosingTypeName(node) : null,
        isStatic: isStatic,
        explicitName: isStatic ? _nameArgument(initializer) : null,
        declaredByHand: true,
        runtimeName: _runtimeName(initializer),
        notifierClasses: providerType.endsWith('NotifierProvider')
            ? _notifierClasses(initializer)
            : const [],
      ));
    }
  }

  String? _enclosingTypeName(AstNode member) {
    final type = member.thisOrAncestorOfType<CompilationUnitMember>();
    return type == null ? null : _classNameOf(type);
  }

  static final _nameLiteral = RegExp(r'''^name:\s*(['"])([^'"$\\]*)\1$''');

  String? _nameArgument(MethodInvocation provider) {
    for (final Object argument in provider.argumentList.arguments) {
      final match = _nameLiteral.firstMatch((argument as AstNode).toSource());
      if (match != null) return match.group(2);
    }
    return null;
  }

  /// The `name:` a hand-written provider passes to Riverpod, if any.
  NameArgument? _runtimeName(MethodInvocation provider) {
    for (final Object argument in provider.argumentList.arguments) {
      if (_argumentLabel(argument) != 'name') continue;
      final value = _argumentValue(argument);
      return value is SimpleStringLiteral
          ? NameArgument(value.value)
          : NameArgument.nonLiteral;
    }
    return null;
  }

  /// The class a `*NotifierProvider` creates: its first type argument, else
  /// what the creation argument tears off (`X.new`) or returns.
  List<String> _notifierClasses(MethodInvocation provider) {
    final typeArguments = provider.typeArguments?.arguments;
    if (typeArguments != null && typeArguments.isNotEmpty) {
      return [_bareTypeName(typeArguments.first.toSource())];
    }
    if (provider.argumentList.arguments.isEmpty) return const [];

    final Object create = provider.argumentList.arguments.first;
    if (create is FunctionExpression) {
      final body = create.body;
      final returned = <Expression?>[
        if (body is ExpressionFunctionBody) body.expression,
        if (body is BlockFunctionBody)
          for (final statement in body.block.statements)
            if (statement is ReturnStatement) statement.expression,
      ];
      return [
        for (var expression in returned)
          if (_constructedClass(expression) case final String name) name,
      ];
    }
    final source = (create as AstNode).toSource();
    return source.endsWith('.new')
        ? [_bareTypeName(source.substring(0, source.length - 4))]
        : const [];
  }

  String? _constructedClass(Expression? expression) {
    final target = expression is CascadeExpression
        ? expression.target
        : expression;
    if (target is MethodInvocation) return target.methodName.name;
    if (target is InstanceCreationExpression) {
      return _bareTypeName(target.constructorName.type.toSource());
    }
    return null;
  }

  /// `prefix.Name<T>?` -> `Name`.
  String _bareTypeName(String source) =>
      source.split('<').first.split('.').last.replaceAll('?', '').trim();

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    _addType(node, const []);
    super.visitMixinDeclaration(node);
  }

  void _addType(CompilationUnitMember node, List<String> supertypes) {
    final name = _classNameOf(node);
    final compilationUnit = node.thisOrAncestorOfType<CompilationUnit>();
    if (name == null || compilationUnit == null) return;
    index.addType(
      name,
      TypeSource(
        node: node,
        filePath: filePath,
        lineInfo: compilationUnit.lineInfo,
        supertypes: supertypes,
      ),
    );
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
    _addType(node, [
      if (node.extendsClause case final clause?)
        _bareTypeName(clause.superclass.toSource()),
      for (final mixin in node.withClause?.mixinTypes ?? const <NamedType>[])
        _bareTypeName(mixin.toSource()),
    ]);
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
          enclosingClass: className,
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
    String? enclosingClass,
  }) {
    final compilationUnit = offsetNode.thisOrAncestorOfType<CompilationUnit>();
    if (compilationUnit == null) return;

    index.addProvider(PendingProvider(
      name: name,
      providerType: providerType,
      filePath: filePath,
      lineInfo: compilationUnit.lineInfo,
      offset: offsetNode.offset,
      source: dependencySource,
      enclosingClass: enclosingClass,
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
  // Also used for mixins, enums and extensions, which name themselves the
  // same ways.
  String? _classNameOf(CompilationUnitMember node) {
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

  static final _providerClass = RegExp(
    r'^(AutoDispose)?'
    r'(State|Future|Stream|StateNotifier|ChangeNotifier|Notifier'
    r'|AsyncNotifier|StreamNotifier)?'
    r'Provider(Family)?$',
  );
  static final _importPrefix = RegExp(r'^_?[a-z]\w*$');
  static const _providerModifiers = {'autoDispose', 'family'};

  /// The Riverpod provider class [call] constructs, or null when it is not
  /// one: `Provider(...)`, `p.NotifierProvider.autoDispose.family<..>(...)`.
  /// Text that merely contains "Provider" does not count.
  String? _getProviderType(MethodInvocation call) {
    final target = call.target;
    final callee = [
      if (target != null) ...target.toSource().split('.'),
      call.methodName.name,
    ];
    final at = callee.indexWhere(_providerClass.hasMatch);
    if (at < 0 || at > 1) return null;
    if (at == 1 && !_importPrefix.hasMatch(callee.first)) return null;
    if (!callee.skip(at + 1).every(_providerModifiers.contains)) return null;
    return callee[at];
  }
}
