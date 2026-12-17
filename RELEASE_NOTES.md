<!-- version: v0.3.4-pf -->
<!--
  The notes for the NEXT release. CI reads this file at tag time and refuses
  to publish if the version marker above does not match the tag, so update
  both in the pull request that ships the change rather than afterwards.
  GitHub's generated commit list is appended below whatever is written here.
-->

A patch fix ("pf") for 0.3.4. The radar itself is the same as 0.3.4; this
release fixes the Linux download.

### The Linux .deb starts on older computers and distros again

The `.deb` in 0.3.3 and 0.3.4 was built on a newer Ubuntu than before, and it
picked up two requirements by accident:

- glibc 2.43, so it would not start on Debian 13, Debian 12, Ubuntu 24.04 or
  older ("version `GLIBC_2.43' not found");
- a CPU with AVX2, so it would not start on most PCs from before about 2013
  ("CPU ISA level is lower than required").

The package is now built on Ubuntu 22.04 again and needs glibc 2.35 or newer
and any 64-bit x86 CPU. A check in the build now stops a package with either
problem from being released again (#93, #94).

If 0.3.4 already runs for you on Linux, Windows or Android, nothing changes
for you. Android and Windows get the same app with the new version number.
