import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/source/line_info.dart';

import '../builder/provider_metadata.dart';
import 'simple_dependency_extractor.dart';

/// A provider declaration found in a source file, before its dependencies are
/// resolved (that needs every file to have been visited).
class PendingProvider {
  PendingProvider({
    required this.name,
    required this.providerType,
    required this.filePath,
    required this.lineInfo,
    required this.offset,
    required this.source,
    this.enclosingClass,
    this.isStatic = false,
    this.explicitName,
    this.notifierClasses = const [],
    this.declaredByHand = false,
    this.runtimeName,
  });

  /// The variable, field or generated name.
  final String name;
  final String providerType;
  final String filePath;
  final LineInfo lineInfo;
  final int offset;

  /// Where the `ref` calls are: the initializer, or the annotated body.
  final AstNode source;

  /// The class (or mixin, ...) [source] is in.
  final String? enclosingClass;
  final bool isStatic;

  /// The `name:` literal of a static field's provider.
  final String? explicitName;

  /// Classes this provider creates as its notifier.
  final List<String> notifierClasses;

  /// Whether it is a variable or field holding a provider, rather than one
  /// `@riverpod` generates.
  final bool declaredByHand;

  /// For a hand-written provider, the `name:` it gives Riverpod: null when
  /// it passes none, [NameArgument.nonLiteral] when it is not a string
  /// literal. Unused for `@riverpod` providers, which the generator names.
  final NameArgument? runtimeName;
}

/// A hand-written provider's `name:` argument, as far as a parse can tell.
class NameArgument {
  const NameArgument(this.literal);

  /// A `name:` that is not a plain string literal: its value is unknown.
  static const nonLiteral = NameArgument(null);

  /// The string, or null for [nonLiteral].
  final String? literal;
}

/// A hand-written provider whose runtime name will not be the one the
/// analyzer records, so DevTools and MCP cannot match it to its
/// dependencies (they show "Provider Name Mismatch").
typedef NamingProblem = ({
  String name,
  String location,
  String? givenName,
});

/// A class or mixin that `ref` calls may live in.
class TypeSource {
  TypeSource({
    required this.node,
    required this.filePath,
    required this.lineInfo,
    this.supertypes = const [],
  });

  final AstNode node;
  final String filePath;
  final LineInfo lineInfo;

  /// Names of the superclass and mixins.
  final List<String> supertypes;
}

/// Collects declarations across files and turns them into metadata.
class ProviderIndex {
  final List<PendingProvider> _providers = [];
  final Map<String, List<TypeSource>> _types = {};

  void addProvider(PendingProvider provider) => _providers.add(provider);

  void addType(String name, TypeSource source) =>
      (_types[name] ??= []).add(source);

  List<ProviderMetadata> resolve() {
    final names = _providerNames();
    // How code refers to a static field, `Class.field`, to its name above.
    final staticNames = {
      for (var i = 0; i < _providers.length; i++)
        if (_providers[i].isStatic)
          '${_providers[i].enclosingClass}.${_providers[i].name}': names[i],
    };

    return [
      for (var i = 0; i < _providers.length; i++)
        _metadata(_providers[i], names[i], staticNames),
    ];
  }

  /// The hand-written providers that pass no `name:`, or a different one
  /// than the analyzer records for them. A `name:` that is not a string
  /// literal is trusted.
  List<NamingProblem> namingProblems() {
    final names = _providerNames();
    return [
      for (var i = 0; i < _providers.length; i++)
        if (_providers[i] case final PendingProvider p
            when p.declaredByHand &&
                p.runtimeName != NameArgument.nonLiteral &&
                p.runtimeName?.literal != names[i])
          (
            name: names[i],
            location:
                '${p.filePath}:${p.lineInfo.getLocation(p.offset).lineNumber}',
            givenName: p.runtimeName?.literal,
          ),
    ];
  }

  /// Top-level providers are known by their variable name. A static field is
  /// known by its `name:` if it has one, else by its field name, qualified
  /// with the class when several declarations would share it (a common
  /// `static final provider`).
  List<String> _providerNames() {
    final uses = <String, int>{};
    for (final provider in _providers) {
      uses.update(provider.name, (n) => n + 1, ifAbsent: () => 1);
    }
    return [
      for (final p in _providers)
        if (!p.isStatic)
          p.name
        else
          p.explicitName ??
              (uses[p.name]! > 1 ? '${p.enclosingClass}.${p.name}' : p.name),
    ];
  }

  ProviderMetadata _metadata(
    PendingProvider provider,
    String name,
    Map<String, String> staticNames,
  ) {
    final dependencies = [
      ...SimpleDependencyExtractor.extractDependencies(
        provider.source,
        provider.filePath,
        provider.lineInfo,
        staticNames: staticNames,
        enclosingClass: provider.enclosingClass,
      ),
    ];

    final visited = <TypeSource>{};
    final pending = [
      for (final type in provider.notifierClasses) (type, provider.filePath),
    ];
    while (pending.isNotEmpty) {
      final (typeName, fromFile) = pending.removeLast();
      final type = _typeNamed(typeName, fromFile);
      if (type == null || !visited.add(type)) continue;
      dependencies.addAll(
        SimpleDependencyExtractor.extractDependencies(
          type.node,
          type.filePath,
          type.lineInfo,
          staticNames: staticNames,
          enclosingClass: typeName,
        ),
      );
      pending.addAll([for (final s in type.supertypes) (s, type.filePath)]);
    }

    final location = provider.lineInfo.getLocation(provider.offset);
    return ProviderMetadata(
      name: name,
      providerType: provider.providerType,
      // A notifier reading its own provider is not a dependency.
      dependencies: [
        for (final d in dependencies)
          if (d.providerName != name) d,
      ],
      location: SourceLocation(
        file: provider.filePath,
        line: location.lineNumber,
        column: location.columnNumber,
      ),
    );
  }

  /// Without resolved imports: the one in [fromFile] wins, else the only
  /// public one of that name.
  TypeSource? _typeNamed(String name, String fromFile) {
    final candidates = _types[name] ?? const [];
    for (final candidate in candidates) {
      if (candidate.filePath == fromFile) return candidate;
    }
    return candidates.length == 1 && !name.startsWith('_')
        ? candidates.single
        : null;
  }
}
