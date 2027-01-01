# Palette layout of the Mac app

Approved 2027-01-01 from rough B.

**Intent.** One long column of controls is awkward to work in. Arrange the window like the colour page of DaVinci
Resolve, with the scopes where its node tree is, while keeping the photo large.

- Left: photo list, top to bottom. Middle: photo, with the zoom buttons on it. Right: one or two scopes over the full
  height; the line between them can be dragged.
- Below, over the full width: a palette with the tabs RAW, Film, Lens, Effects, Print and Scanner. The sections of the
  chosen tab stand side by side, as many columns as fit at 300 pt, all unfolded.
- Tab folds the palette to its tab row, H hides the scopes, ⇧Tab hides everything but the photo and top bar.
- Every panel can be resized; sizes and the chosen tab are remembered.
- Controls, colours and wording stay those of the iPhone app, whose layout does not change.

**Approaches.** (A) Photo list between photo and palette, as in Resolve: the photo gets about half of today's area.
(B) Photo list on the left: about 65 %, chosen. (C) Keep the single column: what this replaces.

**Builder's calls.** A section goes to the shortest column once and stays there, so unfolding one never moves
another column. The lens session survives switching tabs, so depth is not estimated again.
