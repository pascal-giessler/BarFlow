# Parking Shelf items under the notch

## Capacity and drop order

The available width is the distance between the two notch edges. An item
left of the notch can open in place and still be visible. Its zone alone
cannot establish that it is parked.

For a Bartop, take the longest prefix of the Shelf that fits. Use the
matched item window width, which includes spacing. Without a window
match, use the catalog's AX width minus the 2 pt border, plus the spacing
preset. Stop at the first item that would overrun the notch. Watching
follows placement. The remaining items stay on the Shelf in order and
park behind the far divider.

Park those items first, then fill the notch, then place Menu bar items.
Keep the physical order of existing items under the notch. macOS can
exchange them on its own. Before each join, find the leftmost item
still between the divider windows, especially after exposing an item.
Aim at its leading edge or, if the space is empty, the trailing edge of
the far window. Check divider side after each drop and both notch edges
once the row settles.

### Parking on the far window

At 00:08 the 10000 pt request produced a 5016 pt window. Shortening it
to 24 put Ollama behind the divider, but restoring its length exchanged
neighbours again. Three applies failed. An item behind a shortened
divider can still be on screen.

In the controlled run a 1500 pt button produced a window at x−654–862,
with midpoint x104. A ⌘-drag from the item at x900–938 to x60 on that
window put the item at x−654–−616. The divider advanced to x−616–900.
The next hidden item stayed at x−692–−654. No resize was needed.

Keep the button at 1500 pt when both bounds hold. For real window
width W (button plus spacing), check the two extremes of the row.

- With a full notch, the left notch edge minus 3 pt of tolerance minus
  W/2 must clear the display's left edge by more than 8 pt.
- With an empty notch, take the farther right of the notch edge and
  the near window's start at zero button length. Subtract W. The result
  must lie more than 3 pt left of every display sharing that row.

For the 1728 pt display and W = 1516, a right edge at x771 gives a
midpoint at x13. Even x768 leaves x10. Aim 60 pt from the display's
left edge, clamped to at least 8 pt inside and preferably 16 pt before
the midpoint. Relax the latter inset for the last few points of space.
Keep the drop in the real window's left half even if the press shifts
under the notch. Re-read the settled stack. Each parked window must end
at or before the far window's left edge, with AX overlap allowed only
at the divider. No part of the item may reach the display.

On upgrade, measure the saved row at its old length, shrink once and
compare the window order including both dividers. Where the bounds
fail, retain the long divider and the short grip for parking. A press
on an off-screen item still needs the grip. After restoring the previous
length, check the moved item and the hidden stack. If a hidden neighbour
escaped, drop it back onto the full window and check the order again.
Returning an item after its menu closes uses the same direct drop.

### Crowded row at 23:31

The logged index 6 was a planning hint. Verification checked divider
side. Teams stayed at x829–867 after a drop at x980 on Flow's window
(x974–1034). Both were behind the shortened far divider (x1034–1074).
Citrix's press moved from x739 to x784, shifting its drop from x1068
to x1113 past the near divider. It landed at x1091. On retry the far
window had moved to x898–938. Citrix landed at x835, behind it again.
Keep the original drop when compensating for a left-of-notch press
would cross the near window.

The zero-length near window measured 12 pt at launch and 16 pt at rest.
Keeping the initial 6 pt inset on both sides made the button appear
4 pt wide. That fails the 1 pt resize check even in a stationary row.
Measure the inset until the first length change, then keep it fixed so
a pending resize cannot pass verification as a spacing change.

## What the recordings ruled out

The recorded display had a notch at x771–956. Each near divider window
included 16 pt of spacing in addition to its button length.

| Recording | Change | Observation |
| --- | --- | --- |
| `divider-growth.log` | A grew from 24 to 68 | With a fixed right edge of 1032 the left edge would have been 948. The divider passed a 38 pt neighbour and landed at 986–1070. |
| `divider-growth.log` | C grew from 40 to 44 | The divider held at x976, then passed a neighbour instead of starting at 972. B also showed exchanges away from the divider. |
| `edge-spacer.log` | N grew from 1 to 20 | The window held at 953–989, spanning x976 and overlapping the notch by 3 pt. At length 40 it passed two neighbours. |
| `slide-under.log` | N grew from 12 to 84 | With its right edge at 1059 the window would have started at 959, clear of the notch. It still passed the 33 pt neighbour and landed at 992–1092. Lengths 88 and 92 also passed it. |

Neither crossing x976 nor a fixed overlap limit explains both the small
growth that held at x953 and the larger one that failed at x959.
Reconstructing possible earlier exchanges and a landing 20 pt beyond
the notch reproduced older recordings but could not establish a safe
length for a new row. The last build twice stopped with lengths 84–90
ruled out. Returning to the original length restored the original order
in every recorded reset.

### Live fits on 2026-12-15/16

Seven fits on the 1728 pt display (lengths 349 and 111) all ended the same
way. The near window landed at x994 and BarFlow's own 38 pt icon took
x956–994, flush with the notch edge. Every rollback restored the order.
Two follow-ups failed and were reverted:

- A synthesized ⌘-drag of the icon back across the grown divider was
  ignored. The icon's preferred position stayed at 609.
- Accepting the exchange as a closed gap left the icon off-screen
  (`isOnScreen` false at x956), so BarFlow's own menu disappeared. Joins
  dropped at the far window's trailing edge (x950, under the notch) never
  moved an item, and the apply stopped after three attempts.

Do not treat the own icon as the zone's edge, and do not drag it back.

## Applying a Bartop

1. After moves and any Menu bar corrections, read settled windows and
   fresh item frames. Each intended item must be between the dividers
   and within the notch on **both** sides, allowing 3 pt for AX overlap.
   The far window must also end at or beyond the left edge within 3 pt.
   Keep the current length if these checks pass. A blank gap is harmless.
2. For right-side exposure, measure the gap from the notch's right edge
   to the near divider's **window**, excluding the button inset. For a
   gap over 3 pt, grow by the gap once. If a previous fit now extends
   too far under the notch, shorten it once to reclaim that space.
   Verify both edges again and check window and item order, including
   the dividers.
3. On failure, restore the previous length immediately and verify the
   original order before any more moves. Remember the failed geometry
   across refreshes. A changed display, notch, divider or row of Menu bar
   items can allow a fresh attempt.
4. The row packs from the right. Moving just the exposed item would put
   its neighbour in the same gap. Park the whole notch-zone group behind
   the far divider in one plan. The blank far divider now fills the gap.
   Ignore the off-screen order of these items when matching the failed
   geometry. The fallback stays within the same masked apply. Three
   unsettled applies exhaust the Bartop's budget. While held, automatic
   moves and temporary moves for off-screen opens wait for Resume.

The Bartop and Shelf order stay intact. The Island can use app icons and
the usual temporary move to open a parked item. Capture and watching
require the item to be back on-screen.

## Fake replays

The 00:08 replay in `FarDividerTests` starts with the far window ending
at x969 and the near window at x1071–1087. A failed 115 pt fit rolls
back to zero. Parking 1Password, Ollama and Codex advances the far
window to x1071 with no far length writes. The next apply has no moves.

`LiveNotchFitTests` uses the recorded starting positions with scripted
responses. These outcomes exercise both paths without predicting macOS.

| Run | Near window before moves | Scripted result |
| --- | --- | --- |
| 1 | 969–985 at length 0 | The gap closes at length 13. |
| 2 | 1019–1059 at length 24 | An exchange at 87 reverts to 24. Both Shelf items go off-screen. |
| 3 | 951–991 at length 24 | Teams moves left of the divider. The new gap closes at length 55. |
| 4 | 1043–1059 at length 0 | An exchange at 87 reverts to 0. All seven Shelf items go off-screen. |
| 5 | 1043–1059 at length 0 | An exchange at 87 reverts to 0. Both Shelf items go off-screen. |

The crowded replay uses a 1728 pt screen and the notch at x771–956.
The five admitted windows occupy 178 pt (38 + 32 + 32 + 40 + 36).
Seven items park off-screen. With the near window ending at x1090,
a successful fit at length 118 puts its left edge at x956 and the far
window's right edge at x778. The next plan has no moves.
