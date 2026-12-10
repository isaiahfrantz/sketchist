import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gutterpen/bridge/library.dart';
import 'package:gutterpen/home.dart';
import 'package:gutterpen/library.dart';

import 'raster_test.dart' show FakeRasterBackend;

class FakeLibraryBackend implements LibraryBackend {
  FakeLibraryBackend({this.isConfigured = false});

  bool isConfigured;
  String configuredRoot = '/fake/root';
  final List<BookMetaDto> books = [];

  @override
  Future<bool> configured() async => isConfigured;

  @override
  Future<String> defaultRoot() async => '/fake/default';

  @override
  Future<String> root() async => configuredRoot;

  @override
  Future<bool> configureStorage(String r) async {
    configuredRoot = r;
    isConfigured = true;
    return true;
  }

  @override
  Future<List<BookMetaDto>> list() async => List.of(books);

  @override
  Future<BookMetaDto?> createBook(String t) async {
    if (t.trim().isEmpty) return null;
    final b = BookMetaDto(
      id: 'b${books.length}',
      title: t,
      rtl: false,
      updatedAt: 'now',
    );
    books.add(b);
    return b;
  }

  @override
  Future<bool> deleteBook(String id) async {
    books.removeWhere((b) => b.id == id);
    return true;
  }
}

void main() {
  testWidgets('first run asks to configure storage, then shows the shelf',
      (tester) async {
    final lib = FakeLibraryBackend();
    await tester.pumpWidget(MaterialApp(home: HomeGate(library: lib)));
    await tester.pumpAndSettle();
    expect(find.text('Welcome to GutterPen'), findsOneWidget);
    // default root prefilled from the backend
    expect(find.text('/fake/default'), findsOneWidget);
    await tester.tap(find.text('Configure storage'));
    await tester.pumpAndSettle();
    expect(find.text('Your books'), findsOneWidget);
    expect(find.text('No books yet — create your first one.'), findsOneWidget);
    expect(lib.isConfigured, isTrue);
    expect(lib.configuredRoot, '/fake/default');
  });

  testWidgets('shelf creates and lists books', (tester) async {
    final lib = FakeLibraryBackend(isConfigured: true);
    await tester.pumpWidget(MaterialApp(home: HomeGate(library: lib)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Volume One');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.text('Volume One'), findsOneWidget);
    expect(lib.books.length, 1);
  });

  testWidgets('editor routes mouse strokes into the raster backend',
      (tester) async {
    final backend = FakeRasterBackend();
    const book = BookMetaDto(
      id: 'b1',
      title: 'T',
      rtl: false,
      updatedAt: 'n',
    );
    await tester.pumpWidget(
      MaterialApp(home: EditorShell(book: book, backend: backend)),
    );
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(const Offset(240, 220));
    await tester.pump();
    await gesture.moveTo(const Offset(280, 240));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backend.pushes, isNotEmpty, reason: 'mouse stroke must feed Rust');
  });
}