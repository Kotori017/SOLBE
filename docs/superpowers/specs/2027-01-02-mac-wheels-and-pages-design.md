# Wheels, four sliders a column and pages

Approved 2027-01-02 from rough 3.

**Intent.** The palette felt like the vertical list turned sideways. Nothing in it scrolls any more, colour is set on
round controls, and a mouse can make very small changes.

- Round: print Y/M with fast/slow gamma, scanner Y/M with R/B gamma. Everything else is a slider, four to a column.
  The numbers under a wheel can be clicked to type an exact value; they replace the sliders that repeated the wheel.
- What does not fit a tab's first page goes to further pages: dots in the tab row, Page Up/Down, or the open tab again.
- Film, paper and lens show the chosen card, which opens the list. Columns without controls have no line.
- Pointer: a slow hand moves the knob by 1/12, and acceleration starts at four times the speed of the first version.
- The iPhone layout does not change.

**Approaches.** (1) Everything round: values are harder to compare and the travel is short. (2) Sliders only: two values
for one colour. (3) Wheels for pairs, sliders for single values: chosen.

**Builder's calls.** RAW temperature and tint stay sliders, as their centre is the camera's value and differs per photo.
The outer ring of the rough is left out: it would repeat the print exposure slider. A wheel reaches every pair of
values, also both extremes, by mapping the square of values onto the disc.
