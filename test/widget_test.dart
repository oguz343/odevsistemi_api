import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:odevsistemi_api/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('login screen renders', (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(find.text('Odev Sistemi'), findsOneWidget);
    expect(find.text('Giris yap'), findsOneWidget);
  });

  testWidgets('scope refreshes root page when login state changes', (
    tester,
  ) async {
    final state = AppState()
      ..api = ApiClient(baseUrl: 'http://localhost')
      ..isReady = true;

    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(state: state, child: const RootPage()),
      ),
    );

    expect(find.text('Giris yap'), findsOneWidget);

    state.profile = const UserProfile(
      id: '1',
      fullName: 'Admin',
      userName: 'admin',
      roles: ['Admin'],
      requiresPasswordChange: false,
    );
    state.notifyListeners();
    await tester.pump();

    expect(find.text('Giris yap'), findsNothing);
    expect(find.text('Panel'), findsWidgets);
    expect(find.text('Dersler'), findsOneWidget);
  });

  test('normalizes API role values', () {
    expect(
      UserProfile.fromJson({
        'id': '1',
        'fullName': 'Admin',
        'userName': 'admin',
        'role': 'admin',
      }).isAdmin,
      isTrue,
    );
    expect(
      UserProfile.fromJson({
        'id': '2',
        'fullName': 'Yonetici',
        'userName': 'yonetici',
        'roles': [
          {'name': 'Yonetici'},
        ],
      }).isAdmin,
      isTrue,
    );
  });
}
