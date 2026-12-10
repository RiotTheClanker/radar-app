<!-- version: v0.3.4 -->
<!--
  The notes for the NEXT release. CI reads this file at tag time and refuses
  to publish if the version marker above does not match the tag, so update
  both in the pull request that ships the change rather than afterwards.
  GitHub's generated commit list is appended below whatever is written here.
-->

### Storm-relative velocity now uses the real storm motion

Storm-relative velocity used to subtract one fixed motion (from 240° at
12 knots) for every storm, so on most days rotation was harder to see than it
should be. It now subtracts the storms' actual motion, taken in this order:

- the motion you type in yourself, if you've set one;
- the mean motion of the storms NOAA is tracking on that radar;
- an estimate from the nearest weather balloon sounding;
- the old fixed value, only when none of those is available, and labelled as
  assumed.

A label on the map shows which motion is in use and where it came from. Tap it
to type your own direction and speed, or to go back to Automatic.

On archived scans of the Mayfield, Kentucky tornado (2021) and Hurricane
Beryl's tornadoes in Louisiana (2024), the app's storm motion came within 4°
and 2 knots of the one the National Weather Service used.

### Velocity is unfolded

Doppler radar can only measure speeds up to a limit, and faster winds "fold
over" and show with the wrong sign, which can hide or fake rotation. Velocity,
storm-relative velocity and rotation are now unfolded before they're drawn.
Checked against the National Weather Service's own processed velocity on the
same two storms, wrongly folded gates dropped from 2,930 to 20 and from 4,130
to 3. The 3D view gets the same unfolding.
