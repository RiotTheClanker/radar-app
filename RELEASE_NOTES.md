<!-- version: v0.3.3 -->
<!--
  The notes for the NEXT release. CI reads this file at tag time and refuses
  to publish if the version marker above does not match the tag, so update
  both in the pull request that ships the change rather than afterwards.
  GitHub's generated commit list is appended below whatever is written here.
-->

### Android: uninstall once, then updates just work

Android builds are now signed with one permanent key. Earlier releases used a
key that changed on every build, which is why updating in place usually
failed. Android won't install this release over an older one, so **uninstall
the old app once before installing 0.3.3**. From here on, updates install over
the top.

### Faster loops and loading

- Looping Level 2 scans no longer re-reads every scan on each pass, so a
  four-frame loop steps through in a fraction of the time.
- Loop frames now download a few at a time instead of one after another,
  newest first.

### Kinder to your battery and data

- When the app is minimised, in the background or the screen is off, it stops
  checking for new scans, alerts and lightning. When you come back it catches
  up straight away.
- Downloads now give up after a set time instead of waiting forever on a bad
  connection, so the next refresh can try again.

### Fixes

- Watches and advisories no longer blink off the map once a minute when the
  alert list refreshes.
- Lightning reconnects by itself if the feed goes quiet, instead of silently
  stopping until the app is restarted.
- On busy lightning days elsewhere in the world, the full 20 minutes of
  strikes now stays on the map where you're looking.
- If the map's background tiles can't load, the map now says so instead of
  staying black.

### Easier to use on a phone and with a screen reader

- Toolbar and loop buttons are larger on phones.
- Buttons are announced by name to TalkBack and desktop screen readers,
  including whether a toggle is on.
