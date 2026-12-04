import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final name in [
    'node',
    'git',
    'dart',
    'curl',
    'android',
    'opencode',
    'claude',
    'github',
    'npm',
    'bash',
    'snap',
    'tailscale',
    'vscode',
    'neovim',
    'vim',
    'firefox',
    'brave',
    'chromium',
    'python',
    'java',
    'docker',
    'discord',
    'slack',
    'telegram',
    'spotify',
    'steam',
    'obsidian',
    'obs',
    'gimp',
    'blender',
    'figma',
    'notion',
    'zoom',
    'bun',
    'deno',
    'pnpm',
    'yarn',
    'flutter',
    'go',
    'rust',
    'cursor',
    'zed',
    'vlc',
    'thunderbird',
    'libreoffice',
    'inkscape',
    'signal',
    'whatsapp',
    'androidstudio',
    'next',
    'gnome',
  ]) {
    testWidgets('bundled PC icon $name.svg loads', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SvgPicture.asset('assets/app_icons/$name.svg'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final name in ['chrome', 't3', 'firmware']) {
    testWidgets('bundled PC icon $name.png loads', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Image(
              image: AssetImage('assets/app_icons/$name.png'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
