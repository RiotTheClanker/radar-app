<!-- version: v0.3.5 -->
<!--
  The notes for the NEXT release. CI reads this file at tag time and refuses
  to publish if the version marker above does not match the tag, so update
  both in the pull request that ships the change rather than afterwards.
  GitHub's generated commit list is appended below whatever is written here.
-->

### The Linux .deb starts on older computers and distros again

The `.deb` in 0.3.3 and 0.3.4 was built on a newer Ubuntu than before, and it
picked up two requirements by accident:

- glibc 2.43, so it would not start on Debian 13, Debian 12, Ubuntu 24.04 or
  older ("version `GLIBC_2.43' not found");
- a CPU with AVX2, so it would not start on most PCs from before about 2013
  ("CPU ISA level is lower than required").

The package is built on Ubuntu 22.04 again and needs glibc 2.35 or newer and
any 64-bit x86 CPU. A check in the build now stops a package with either
problem from being released again (#93, #94).

### Zooming out and back in no longer downloads everything again

Zooming out to the national mosaic used to download the last six mosaics
every time, and zooming back in downloaded the local radar's loop again. The
app now keeps what it has already downloaded, so switching back and forth only
fetches scans that are new since last time. Storm tracks and mesocyclones reuse
the same files too (#96).
