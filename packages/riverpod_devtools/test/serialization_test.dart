import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';
import 'package:riverpod_devtools/src/utils/serialization.dart';

/// An object whose toString() is a class-like string longer than the
/// serializer's string cap, used to verify truncated strings are not parsed.
class _LongToString {
  @override
  String toString() => 'Huge(field: ${'y' * 10000})';
}

class TestObject {
  final String id;
  TestObject? child;

  TestObject(this.id);

  @override
  String toString() => 'TestObject(id: $id)';
}

/// Mimics Riverpod's AsyncData.toString() without depending on Riverpod
class FakeAsyncData {
  @override
  String toString() => 'AsyncData<int>(value: 5)';
}

class FakeAsyncLoading {
  @override
  String toString() => 'AsyncLoading<int>()';
}

class FakeAsyncError {
  @override
  String toString() =>
      'AsyncError<int>(error: Exception: boom, stackTrace: #0 main)';
}

/// A model whose toJson() contains values json.encode can't handle directly.
class ModelWithUnsafeToJson {
  Map<String, Object?> toJson() => {
        'name': 'test',
        'createdAt': DateTime.utc(2026, 1, 1),
        'nested': [
          DateTime.utc(2026, 1, 2),
          {'inner': DateTime.utc(2026, 1, 3)},
        ],
      };
}

/// A model whose toJson() contains non-finite doubles, which json.encode
/// cannot handle (and developer.postEvent has no toEncodable fallback).
class ModelWithNonFiniteToJson {
  Map<String, Object?> toJson() => {
        'ratio': double.infinity,
        'delta': double.negativeInfinity,
        'score': double.nan,
        'finite': 3.5,
        'nested': [
          double.infinity,
          {'inner': double.nan},
        ],
      };
}

/// A model whose toString() carries a non-finite number in the
/// "ClassName(prop: val)" shape the serializer parses into structure.
class StatsWithInfinity {
  @override
  String toString() => 'Stats(ratio: Infinity, count: 3)';
}

void main() {
  group('serializeValue', () {
    test('handles null', () {
      final result = serializeValue(null);
      expect(result['type'], 'null');
      expect(result['value'], null);
    });

    test('handles primitives', () {
      expect(serializeValue(123)['string'], '123');
      expect(serializeValue(true)['string'], 'true');
      expect(serializeValue('hello')['string'], 'hello');
    });

    test('handles lists', () {
      final list = [1, 'two'];
      final result = serializeValue(list);
      expect(result['items'], isNotNull);
      expect((result['items'] as List).length, 2);
    });

    test('handles maps', () {
      final map = {'one': 1, 'two': 2};
      final result = serializeValue(map);
      expect(result['entries'], isNotNull);
      expect((result['entries'] as List).length, 2);
    });

    test('handles recursion depth limit', () {
      // Create a deeply nested list: [[[[[[...]]]]]]
      dynamic deepList = [];
      for (var i = 0; i < 15; i++) {
        deepList = [deepList];
      }

      final result = serializeValue(deepList);

      // We expect at some level to find <Max Depth Exceeded>
      bool foundMaxDepthMsg = false;
      dynamic current = result;
      while (current is Map) {
        if (current['value'] == '<Max Depth Exceeded>') {
          foundMaxDepthMsg = true;
          break;
        }
        if (current['items'] != null && (current['items'] as List).isNotEmpty) {
          current = (current['items'] as List)[0];
        } else {
          break;
        }
      }
      expect(foundMaxDepthMsg, isTrue, reason: 'Should hit max depth');
    });

    test('detects real AsyncValue states', () {
      final data = serializeValue(const AsyncData<int>(5));
      expect(data['asyncState'], 'data');
      expect(data['value'], {'value': 5});

      final loading = serializeValue(const AsyncLoading<int>());
      expect(loading['asyncState'], 'loading');

      final error =
          serializeValue(const AsyncError<int>('boom', StackTrace.empty));
      expect(error['asyncState'], 'error');
    });

    group('AsyncValue fields are read, not parsed from toString()', () {
      test('an error message with a comma stays whole', () {
        final error = serializeValue(AsyncError<int>(
          StateError('boom, with a comma: and more'),
          StackTrace.empty,
        ));
        expect(error['value'], {
          'error': 'Bad state: boom, with a comma: and more',
          'stackTrace': '',
        });
        expect(error.containsKey('lossy'), isFalse);
      });

      test('a String value that looks like a number stays a String', () {
        expect(serializeValue(const AsyncData<String>('42'))['value'],
            {'value': '42'});
        expect(serializeValue(const AsyncData<String>('a, b'))['value'],
            {'value': 'a, b'});
      });

      test('loading has no fields; data keeps null and typed values', () {
        expect(serializeValue(const AsyncLoading<int>())['value'], isEmpty);
        expect(serializeValue(const AsyncData<int?>(null))['value'],
            {'value': null});
        expect(serializeValue(const AsyncData<bool>(true))['value'],
            {'value': true});
        expect(serializeValue(const AsyncData<List<int>>([1, 2]))['value'],
            {'value': [1, 2]});
      });

      test('a class value is parsed like any other toString()', () {
        expect(serializeValue(const AsyncData<Object>(_Point()))['value'], {
          'value': {
            'type': 'Point',
            'value': {'x': 1, 'y': 2},
          },
        });
      });

      test('a long error message is cut and flagged lossy', () {
        final error = serializeValue(
            AsyncError<int>('x' * 5000, StackTrace.empty));
        expect((error['value'] as Map)['error'], hasLength(4001));
        expect(error['lossy'], isTrue);
      });

      test('an error whose toString() throws gets a placeholder', () {
        final error = serializeValue(
            AsyncError<int>(_ThrowingToString(), StackTrace.empty));
        expect((error['value'] as Map)['error'],
            '<toString() threw StateError>');
        expect(error['lossy'], isTrue);
      });
    });

    test('a class whose toString() merely looks like AsyncValue gets no '
        'asyncState (#143)', () {
      for (final fake in [FakeAsyncData(), FakeAsyncLoading(), FakeAsyncError()]) {
        expect(serializeValue(fake).containsKey('asyncState'), isFalse);
      }
    });

    group('strings are kept verbatim (#143)', () {
      for (final s in [
        'Error (code: 42)',
        'Call me (at: 5pm) tomorrow',
        'AsyncLoading is slow',
        'Point(x: 1)',
      ]) {
        test(s, () {
          final result = serializeValue(s);
          expect(result, {'type': 'String', 'string': s});
        });
      }

      test('inside collections too', () {
        final result = serializeValue(['Error (code: 42)']);
        final item = (result['items']! as List).single as Map;
        expect(item['string'], 'Error (code: 42)');
        expect(item.containsKey('value'), isFalse);
      });
    });

    test('a throwing toString() yields a placeholder, not an exception '
        '(#143)', () {
      final result = serializeValue(_ThrowingToString());
      expect(result['type'], '_ThrowingToString');
      expect(result['string'], contains('toString() threw'));
      expect(result['lossy'], isTrue);
      expect(() => jsonEncode(result), returnsNormally);
    });

    test('a map key whose toString() throws yields a placeholder key', () {
      // Over 100 entries, so the map's own toString() is skipped and each
      // key's toString() is called directly.
      final map = <Object, int>{
        _ThrowingToString(): 0,
        for (var i = 1; i <= 100; i++) i: i,
      };
      final result = serializeValue(map);
      final entries = result['entries'] as List;
      expect(entries.first['key'], '<toString() threw StateError>');
      expect(result['lossy'], isTrue);
      expect(() => jsonEncode(result), returnsNormally);
    });

    test('parsing that drops text from toString() is flagged lossy (#143)',
        () {
      final result = serializeValue(_TrailingText());
      expect(result['value'], {'a': 1});
      expect(result['lossy'], isTrue);
      expect(serializeValue(TestObject('x')).containsKey('lossy'), isFalse);
    });

    group('toJson() output obeys the size caps (#144)', () {
      test('long lists, maps and strings are cut and flagged', () {
        final result = serializeValue(_BigToJson());
        expect(result['lossy'], isTrue);
        final value = result['value']! as Map;
        final items = value['items']! as List;
        expect(items, hasLength(101));
        expect(items.last, '… 99900 more items');
        final map = value['map']! as Map;
        expect(map, hasLength(101));
        expect(map['…'], '4900 more entries');
        expect((value['s']! as String).length, lessThan(4100));
        expect(jsonEncode(result).length, lessThan(20000));
      });

      test('small toJson() output is untouched and not lossy', () {
        final result = serializeValue(ModelWithUnsafeToJson());
        expect(result.containsKey('lossy'), isFalse);
      });
    });

    test('a huge collection is not fully stringified (#144)', () {
      final result = serializeValue(List.generate(100000, (i) => i));
      expect((result['string']! as String).length, lessThan(200));
      expect(result['totalItems'], 100000);
    });

    test('sanitizes non-JSON-encodable leaves in toJson() output', () {
      final result = serializeValue(ModelWithUnsafeToJson());
      final value = result['value'] as Map;

      expect(value['name'], 'test');
      expect(value['createdAt'], isA<String>());
      final nested = value['nested'] as List;
      expect(nested[0], isA<String>());
      expect((nested[1] as Map)['inner'], isA<String>());
      // The whole event must survive json.encode without a toEncodable
      // fallback, as developer.postEvent has none.
      expect(() => jsonEncode(result), returnsNormally);
    });

    group('non-finite numbers (Infinity/-Infinity/NaN)', () {
      test('a top-level non-finite double is encodable', () {
        for (final value in [
          double.infinity,
          double.negativeInfinity,
          double.nan,
        ]) {
          final result = serializeValue(value);
          // The number itself is only carried as its `string` form, which is
          // json-safe; the event must survive json.encode regardless.
          expect(() => jsonEncode(result), returnsNormally,
              reason: 'failed for $value');
        }
      });

      test('sanitizes non-finite doubles in toJson() output', () {
        final result = serializeValue(ModelWithNonFiniteToJson());
        final value = result['value'] as Map;

        expect(value['ratio'], 'Infinity');
        expect(value['delta'], '-Infinity');
        expect(value['score'], 'NaN');
        // Finite numbers are left as-is.
        expect(value['finite'], 3.5);

        final nested = value['nested'] as List;
        expect(nested[0], 'Infinity');
        expect((nested[1] as Map)['inner'], 'NaN');

        // The whole event must survive json.encode without a toEncodable
        // fallback, as developer.postEvent has none.
        expect(() => jsonEncode(result), returnsNormally);
      });

      test('does not parse a non-finite toString() number into a live double',
          () {
        final result = serializeValue(StatsWithInfinity());
        final value = result['value'] as Map;

        // The non-finite field stays a string; the finite one still parses.
        expect(value['ratio'], 'Infinity');
        expect(value['count'], 3);
        expect(() => jsonEncode(result), returnsNormally);
      });
    });

    test('handles circular references', () {
      final obj1 = TestObject('1');
      final obj2 = TestObject('2');
      obj1.child = obj2;
      obj2.child = obj1; // Cycle

      // Serialize circular structure (manual map construction simulation)
      // Since our custom object is not a Map/List, serializeValue relies on toString/reflection fallback
      // or we can test with Maps which are easier to cycle in Dart without mirrors if we use dynamic?
      // Actually, serializeValue uses recursion for Maps/Lists.

      final map1 = <String, dynamic>{'name': 'map1'};
      final map2 = <String, dynamic>{'name': 'map2'};
      map1['next'] = map2;
      map2['prev'] = map1;

      final result = serializeValue(map1);
      final entries = result['entries'] as List;
      final nextEntry = entries.firstWhere((e) => e['key'] == 'next')['value'];
      final nextEntries = nextEntry['entries'] as List;
      final prevEntry =
          nextEntries.firstWhere((e) => e['key'] == 'prev')['value'];

      expect(prevEntry['value'], '<Cyclic Reference>');
      expect(prevEntry['lossy'], true);
    });

    test('marks a max-depth-exceeded value as lossy', () {
      dynamic deepList = [];
      for (var i = 0; i < 15; i++) {
        deepList = [deepList];
      }

      final result = serializeValue(deepList);

      dynamic current = result;
      var foundLossy = false;
      while (current is Map) {
        if (current['value'] == '<Max Depth Exceeded>') {
          foundLossy = current['lossy'] == true;
          break;
        }
        if (current['items'] != null && (current['items'] as List).isNotEmpty) {
          current = (current['items'] as List)[0];
        } else {
          break;
        }
      }
      expect(foundLossy, isTrue);
    });

    test('a normal value is not marked lossy', () {
      expect(serializeValue(5).containsKey('lossy'), isFalse);
      expect(serializeValue('hi').containsKey('lossy'), isFalse);
    });

    group('breadth/size caps', () {
      test('caps a large List and reports the true size', () {
        final result = serializeValue(List<int>.generate(5000, (i) => i));

        expect((result['items'] as List).length, 100);
        expect(result['truncated'], true);
        expect(result['totalItems'], 5000);
        expect(result['lossy'], true);
        // The capped payload is still encodable.
        expect(() => jsonEncode(result), returnsNormally);
      });

      test('caps a large Map and reports the true size', () {
        final big = {for (var i = 0; i < 5000; i++) 'k$i': i};
        final result = serializeValue(big);

        expect((result['entries'] as List).length, 100);
        expect(result['truncated'], true);
        expect(result['totalItems'], 5000);
        expect(result['lossy'], true);
      });

      test('caps a large Set and reports the true size', () {
        final result = serializeValue(List<int>.generate(5000, (i) => i).toSet());

        expect((result['items'] as List).length, 100);
        expect(result['totalItems'], 5000);
        expect(result['lossy'], true);
      });

      test('a collection at the cap is not marked truncated', () {
        final result = serializeValue(List<int>.generate(100, (i) => i));

        expect((result['items'] as List).length, 100);
        expect(result.containsKey('truncated'), isFalse);
        expect(result.containsKey('lossy'), isFalse);
      });

      test('caps a very long string value and flags it lossy', () {
        final result = serializeValue('x' * 10000);

        final string = result['string'] as String;
        expect(string.length, lessThan(10000));
        expect(string.endsWith('…'), isTrue);
        expect(result['lossy'], true);
      });

      test('does not parse a truncated ClassName(...) string into structure', () {
        // A giant "class-like" string must not be parsed (which would produce
        // misleading fields from a cut-off representation).
        final result = serializeValue(_LongToString());

        expect(result.containsKey('value'), isFalse);
        expect(result['string'], isA<String>());
        expect(result['lossy'], true);
      });
    });

    test('a shared object beyond the depth limit is not later mislabeled '
        'as a cyclic reference', () {
      // `shared` sits at depth 11 down one path (past the limit) and depth
      // 1 down another. The deep path is serialized first; it must not leave
      // `shared` marked as "seen", which would make the shallow, genuinely
      // non-cyclic occurrence report a false cycle.
      final shared = <String, dynamic>{'leaf': 1};
      Map<String, dynamic> deep = shared;
      for (var i = 0; i < 10; i++) {
        deep = {'n': deep};
      }
      final root = <String, dynamic>{'deep': deep, 'shallow': shared};

      final entries = serializeValue(root)['entries'] as List;
      final shallow =
          entries.firstWhere((e) => e['key'] == 'shallow')['value'] as Map;

      expect(shallow['value'], isNot('<Cyclic Reference>'));
      final leafEntries = shallow['entries'] as List;
      expect(leafEntries.single['key'], 'leaf');
    });
  });
}

class _ThrowingToString {
  @override
  String toString() => throw StateError('boom');
}

class _TrailingText {
  @override
  String toString() => 'Foo(a: 1) and more text';
}

class _BigToJson {
  Map<String, Object?> toJson() => {
        'items': List.generate(100000, (i) => i),
        'map': {for (var i = 0; i < 5000; i++) 'k$i': i},
        's': 'x' * 100000,
      };
}

class _Point {
  const _Point();

  @override
  String toString() => 'Point(x: 1, y: 2)';
}
