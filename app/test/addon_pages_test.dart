/// Pages an addon item opens: which links are accepted, how templates fill,
/// and where an opened page may then go.
///
/// These are the rules that keep "an addon is data" true once a web page is
/// involved — a link cannot smuggle a password or another scheme, a feed
/// cannot point the window at a file on this device, and a page cannot
/// wander into the rest of the disk — so they are pinned here rather than
/// trusted to the UI.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:radar_app/data/addon_pages.dart';

void main() {
  group('web links', () {
    test('https and http are pages; http is marked unencrypted', () {
      final s = AddonPage.web('https://cams.example.org/view?id=12')!;
      expect(s.encrypted, isTrue);
      expect(s.isFile, isFalse);
      expect(s.where, 'cams.example.org');
      final p = AddonPage.web('http://cams.example.org/')!;
      expect(p.encrypted, isFalse);
    });

    test('your own server and the LAN count as local pages', () {
      expect(AddonPage.web('http://localhost:8080/')!.where, 'localhost:8080');
      expect(AddonPage.web('http://192.168.1.20/cam')!.where, '192.168.1.20');
    });

    for (final bad in [
      'javascript:alert(1)',
      'file:///etc/passwd',
      'ftp://example.org/x',
      'intent://scan#Intent;end',
      'data:text/html,<b>x</b>',
      'https:///nohost',
      'https://bank.example.com@evil.example/',
      'https://user:pass@cam.local/',
      'cams.example.org',
      '',
    ]) {
      test('refuses "$bad"', () => expect(AddonPage.web(bad), isNull));
    }
  });

  group('where an opened page may go', () {
    final web = AddonPage.web('https://cams.example.org/')!;
    final local = AddonPage.file('/x/pack/cams/index.html', '/x/pack');

    test('the web may go anywhere on the web', () {
      expect(web.allows('https://www.modot.org/map'), isTrue);
      expect(web.allows('http://192.168.1.5/'), isTrue);
      expect(web.allows('about:blank'), isTrue);
    });

    test('the web never opens a local file', () {
      expect(web.allows('file:///x/pack/cams/index.html'), isFalse);
      expect(web.allows('file:///etc/passwd'), isFalse);
    });

    for (final bad in [
      'javascript:alert(1)',
      'data:text/html,hi',
      'intent://x#Intent;end',
      'mailto:a@b.c',
      'tel:5551234',
      'myapp://open',
      'not a url at all %%',
    ]) {
      test('refuses $bad', () {
        expect(web.allows(bad), isFalse);
        expect(local.allows(bad), isFalse);
      });
    }

    test('a local page stays inside its addon', () {
      expect(local.isFile, isTrue);
      expect(local.where, 'file in this addon');
      expect(local.allows('file:///x/pack/cams/i70.html'), isTrue);
      expect(local.allows('file:///x/pack/other.html'), isTrue);
      expect(local.allows('file:///x/pack-evil/a.html'), isFalse);
      expect(local.allows('file:///x/secret.txt'), isFalse);
      expect(local.allows('file:///x/pack/../secret.txt'), isFalse);
      expect(local.allows('file:///home/u/.ssh/id_rsa'), isFalse);
      // It can still link out to the web.
      expect(local.allows('https://example.org/'), isTrue);
    });

    test('Windows paths compare without regard to case or slashes', () {
      final w = AddonPage.file(
        r'C:\Users\D\.config\taa-yuku-radar\addons\pack/cams.html',
        r'C:\Users\D\.config\taa-yuku-radar\addons\pack',
      );
      expect(w.isFile, isTrue);
      expect(
        w.allows('file:///c:/users/d/.config/taa-yuku-radar/addons/pack/b.html'),
        isTrue,
      );
      expect(w.allows('file:///C:/Windows/win.ini'), isFalse);
    });
  });

  group('templates', () {
    test('fields are percent-encoded into the link', () {
      expect(
        fillPageTemplate(
          'https://cams.example.org/view?id={id}&n={name}',
          {'id': 12, 'name': 'I-70 & Fifth'},
        ),
        'https://cams.example.org/view?id=12&n=I-70%20%26%20Fifth',
      );
    });

    test('a template that is only a field takes it as the whole link', () {
      expect(
        fillPageTemplate('{url}', {'url': 'https://x.example/a?b=c'}),
        'https://x.example/a?b=c',
      );
    });

    test('a missing or empty field means no page', () {
      expect(fillPageTemplate('https://x/{id}', {}), isNull);
      expect(fillPageTemplate('https://x/{id}', {'id': ''}), isNull);
      expect(fillPageTemplate('https://x/{id}', {'id': null}), isNull);
      expect(fillPageTemplate('https://x/{id}', {'id': {'a': 1}}), isNull);
    });

    test('field names match regardless of case', () {
      expect(fillPageTemplate('https://x/{ID}', {'id': 'a'}), 'https://x/a');
    });

    test('a filled template must be a web page', () {
      expect(pageFromTemplate('{url}', {'url': 'file:///etc/passwd'}), isNull);
      expect(pageFromTemplate('{url}', {'url': 'javascript:alert(1)'}), isNull);
      expect(
        pageFromTemplate('{url}', {'url': 'https://u:p@cam.example/'}),
        isNull,
      );
      expect(
        pageFromTemplate('https://cams.example.org/{id}', {'id': 7})!.uri,
        Uri.parse('https://cams.example.org/7'),
      );
    });

    test('an unmatched brace is a problem; placeholders are not', () {
      expect(pageTemplateProblem('https://x/{id}'), isNull);
      expect(pageTemplateProblem('https://x/{id'), isNotNull);
      expect(pageTemplateProblem('https://x/id}'), isNotNull);
      expect(isPageTemplate('https://x/{id}'), isTrue);
      expect(isPageTemplate('https://x/'), isFalse);
    });
  });
}
