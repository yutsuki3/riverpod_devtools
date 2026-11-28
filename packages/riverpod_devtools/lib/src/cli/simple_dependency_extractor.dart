import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

import '../builder/provider_metadata.dart';
import '../static_dependencies.dart';

/// Simplified dependency extractor for CLI use (no build_runner dependency)
class SimpleDependencyExtractor {
  /// Extract dependencies from a provider initializer expression, or from
  /// any other AST node containing `ref.watch`/`read`/`listen` calls (e.g. a
  /// `@riverpod` function body or a notifier class).
  ///
  /// [staticNames] maps `Class.field` to the name of the provider a static
  /// field declares; [enclosingClass] is the class an unqualified field name
  /// belongs to.
  static List<DependencyInfo> extractDependencies(
    AstNode initializer,
    String filePath,
    LineInfo lineInfo, {
    Map<String, String> staticNames = const {},
    String? enclosingClass,
  }) {
    final dependencies = <DependencyInfo>[];
    final visitor = _RefCallVisitor(
      dependencies,
      filePath,
      lineInfo,
      staticNames,
      enclosingClass,
    );
    initializer.visitChildren(visitor);
    return dependencies;
  }
}

/// AST visitor that finds ref.watch/read/listen calls
class _RefCallVisitor extends RecursiveAstVisitor<void> {
  final List<DependencyInfo> dependencies;
  final String filePath;
  final LineInfo lineInfo;
  final Map<String, String> staticNames;
  final String? enclosingClass;

  _RefCallVisitor(
    this.dependencies,
    this.filePath,
    this.lineInfo,
    this.staticNames,
    this.enclosingClass,
  );

  /// A static field in a scanned class declares its own provider; its `ref`
  /// calls are not the class's.
  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (!node.isStatic) super.visitFieldDeclaration(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Check if this is a ref.watch/read/listen call
    final target = node.target;
    final methodName = node.methodName.name;

    // Check for ref.watch/read/listen
    if (_isRefTarget(target) && _isRefMethod(methodName)) {
      final providerName =
          _extractProviderName(node.argumentList.arguments.toList());
      if (providerName != null) {
        final dependencyType = _getDependencyType(methodName);
        if (dependencyType != null) {
          dependencies.add(DependencyInfo(
            providerName: providerName,
            type: dependencyType,
            location: _getLocation(node),
          ));
        }
      }
    }

    super.visitMethodInvocation(node);
  }

  /// `ref`, `this.ref`, or the `_ref` a `StateNotifier` commonly keeps.
  static const _refs = {'ref', '_ref', 'this.ref', 'this._ref'};

  bool _isRefTarget(Expression? target) =>
      target != null && _refs.contains(target.toSource());

  /// Check if the method name is watch, read, or listen
  bool _isRefMethod(String methodName) {
    return methodName == 'watch' ||
        methodName == 'read' ||
        methodName == 'listen';
  }

  /// Extract provider name from method arguments
  String? _extractProviderName(List<Object?> arguments) {
    if (arguments.isEmpty) return null;

    final firstArg = _asExpression(arguments.first);
    if (firstArg == null) return null;
    return _getProviderNameFromExpression(firstArg);
  }

  /// `ArgumentList.arguments`'s element type changed across analyzer
  /// versions: pre-14 it's `NodeList<Expression>` (a positional argument
  /// simply *is* an Expression); 14+ it's `NodeList<Argument>`, a new sealed
  /// interface implemented by both `Expression` (positional) and the new
  /// `NamedArgument` (`.argumentExpression` unwraps to the value). This is a
  /// genuine breaking type change — `Argument`/`NamedArgument` don't exist
  /// pre-14, and the old `NamedExpression` was removed in 14 — so it can't
  /// be bridged with a single static type; resolve dynamically instead, the
  /// same way `ClassDeclaration.name`/`.members` are bridged in analyzer.dart.
  ///
  /// A positional argument's *runtime* type is `Expression` on every
  /// version (14+ only added the `Argument` interface on top of it), so the
  /// fast path below handles the common case — including on 14+ — without
  /// any dynamic call. `ref.watch`/`read`/`listen` never take a named
  /// argument, so the `.argumentExpression` fallback (14+ only) is
  /// unreachable in practice; it exists purely so a genuinely-named argument
  /// degrades to "not extracted" instead of being silently mismatched.
  Expression? _asExpression(Object? argument) {
    if (argument is Expression) return argument;
    final dynamic dynArg = argument;
    try {
      // ignore: avoid_dynamic_calls
      final expr = dynArg.argumentExpression;
      if (expr is Expression) return expr;
    } catch (_) {
      // Not present on this analyzer version (pre-14) or an unrecognized
      // argument shape; treat as unextractable.
    }
    return null;
  }

  /// Members that read a provider in another form (`counterProvider.notifier`,
  /// `userProvider.future`): the provider is the expression before them.
  static const _modifiers = {'notifier', 'future', 'stream'};

  /// Methods that derive a listenable from a provider (`x.select(...)`).
  static const _derivingMethods = {'select', 'selectAsync'};

  /// Get provider name from an expression. Without type resolution an import
  /// prefix (`providers.counterProvider`) and a modifier
  /// (`counterProvider.notifier`) look alike, so known modifiers are skipped.
  String? _getProviderNameFromExpression(Expression expr) {
    // ref.watch(counterProvider), or a static field of the enclosing class
    if (expr is SimpleIdentifier) {
      return staticNames['$enclosingClass.${expr.name}'] ?? expr.name;
    }

    // Repo.provider, also behind an import prefix
    final staticName = _staticName(expr);
    if (staticName != null) return staticName;

    // providers.counterProvider, or counterProvider.notifier
    if (expr is PrefixedIdentifier) {
      return _modifiers.contains(expr.identifier.name)
          ? expr.prefix.name
          : expr.identifier.name;
    }

    // prefix.counterProvider.notifier, userFamily(1).future
    if (expr is PropertyAccess) {
      final target = expr.target;
      if (_modifiers.contains(expr.propertyName.name) && target != null) {
        return _getProviderNameFromExpression(target);
      }
      return expr.propertyName.name;
    }

    // counterProvider.select(...), or a family call: userFamily(1),
    // prefix.userFamily(1) (unresolved, a call parses as a method invocation)
    if (expr is MethodInvocation) {
      final target = expr.target;
      if (_derivingMethods.contains(expr.methodName.name) && target != null) {
        return _getProviderNameFromExpression(target);
      }
      // A static family: Repo.byId(1)
      final qualified = target == null
          ? '$enclosingClass.${expr.methodName.name}'
          : '${target.toSource().split('.').last}.${expr.methodName.name}';
      return staticNames[qualified] ?? expr.methodName.name;
    }

    // (someExpression)(id)
    if (expr is FunctionExpressionInvocation) {
      return _getProviderNameFromExpression(expr.function);
    }

    return null;
  }

  String? _staticName(Expression expr) {
    if (expr is! PrefixedIdentifier && expr is! PropertyAccess) return null;
    final parts = expr.toSource().split('.');
    if (parts.length < 2) return null;
    return staticNames[parts.sublist(parts.length - 2).join('.')];
  }

  /// Get DependencyType from method name
  DependencyType? _getDependencyType(String methodName) {
    switch (methodName) {
      case 'watch':
        return DependencyType.watch;
      case 'read':
        return DependencyType.read;
      case 'listen':
        return DependencyType.listen;
      default:
        return null;
    }
  }

  /// Get source location for an AST node
  SourceLocation _getLocation(AstNode node) {
    final location = lineInfo.getLocation(node.offset);
    return SourceLocation(
      file: filePath,
      line: location.lineNumber,
      column: location.columnNumber,
    );
  }
}
