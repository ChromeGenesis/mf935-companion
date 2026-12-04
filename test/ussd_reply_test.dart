import 'package:flutter_test/flutter_test.dart';
import 'package:zte_mf935_app/core/ussd_reply.dart';

void main() {
  group('formatUssdReply', () {
    test('normalises HTML breaks and entities', () {
      expect(
        formatUssdReply('1 Data<br/>2 Airtime&amp;More&nbsp;plans'),
        '1 Data\n2 Airtime&More plans',
      );
      expect(
        formatUssdReply('<p>Balance</p><p>2.5GB left</p>'),
        'Balance\n2.5GB left',
      );
    });

    test('normalises URL-encoded breaks', () {
      expect(
        formatUssdReply('1 Data%0A2 Airtime%0D%0A3 Voice'),
        '1 Data\n2 Airtime\n3 Voice',
      );
    });

    test('drops the gateway CON/END envelope', () {
      expect(formatUssdReply('CON 1 Data\n2 Airtime'), '1 Data\n2 Airtime');
      expect(formatUssdReply('END Your balance is 2GB'), 'Your balance is 2GB');
      // Only the leading envelope goes; a word later in the body stays.
      expect(formatUssdReply('1 Continue'), '1 Continue');
    });

    test('repairs glued numbered menus', () {
      expect(formatUssdReply('1.Data Plans 2.SMS 3.Voice').split('\n'), [
        '1. Data Plans',
        '2. SMS',
        '3. Voice',
      ]);
    });

    test('leaves decimals and clock shapes alone', () {
      expect(
        formatUssdReply('You have 1.5GB left till 15:09:18'),
        'You have 1.5GB left till 15:09:18',
      );
    });

    test('is idempotent', () {
      const raw =
          'CON Your Balances Are:*Binge Bundle: 0.00MB till 15-09-2026 '
          '05:09:18,\r\nWeekly Bundle: 29990.35MB till 28-09-2026 '
          '02:09:12,<br>*n Next';
      final once = formatUssdReply(raw);
      expect(formatUssdReply(once), once);
      expect(once, contains('Are:\n*Binge Bundle'));
      expect(once, contains('05:09:18,\nWeekly Bundle'));
    });
  });

  group('parseUssdReply', () {
    test('punctuated menu options become blocks in reading order', () {
      final view = parseUssdReply(
        'Choose:\n1. Buy data\n2) Check balance\n* Next',
        menu: true,
      );
      expect(view.hasOptions, isTrue);
      final options = view.blocks.whereType<UssdOptionBlock>().toList();
      expect(options.map((o) => o.key), ['1', '2', '*']);
      expect(options.map((o) => o.label), [
        'Buy data',
        'Check balance',
        'Next',
      ]);
      expect(view.blocks.first, isA<UssdTextBlock>());
      expect((view.blocks.first as UssdTextBlock).text, 'Choose:');
    });

    test('spaced menus need at least two options', () {
      final view = parseUssdReply('1 Buy data\n2 Check balance', menu: true);
      expect(view.blocks.whereType<UssdOptionBlock>().length, 2);

      // A one-line amount is a balance line, not a menu.
      final single = parseUssdReply('1 GB remaining', menu: true);
      expect(single.hasOptions, isFalse);
    });

    test('plan labels are options inside a live menu', () {
      final view = parseUssdReply('9 8GB @N250\n* Next', menu: true);
      expect(view.blocks.whereType<UssdOptionBlock>().map((o) => o.key), [
        '9',
        '*',
      ]);
    });

    test('terminal replies never become menus', () {
      final view = parseUssdReply('1. 1GB\n2. 2GB', menu: false);
      expect(view.hasOptions, isFalse);
      expect(view.blocks.single, isA<UssdTextBlock>());
    });
  });
}
