# BarFlow

A macOS utility that keeps every **Menu bar item** reachable when the notch and limited width hide them, by moving overflow to a second row and letting the user switch between arrangements.

## Language

**Menu bar**:
The system bar along the top of the screen that hosts app menus and **Menu bar items**.
_Avoid_: Toolbar, status bar, top bar

**Menu bar item**:
One icon or extra that an app places in the right-hand side of the **Menu bar**.
_Avoid_: Status item, tray icon, toolbar app, extra

**Shelf**:
BarFlow's second row, shown below the **Menu bar**, holding the **Menu bar items** that are not shown in the **Menu bar** itself.
_Avoid_: Second row, underbar, overflow bar, hidden section

**Bartop**:
A named arrangement placing every **Menu bar item** in the **Menu bar**, on the **Shelf** or **Hidden**, in order; the user switches between Bartops the way they switch macOS desktops. All Bartops share one **Menu bar** row and differ in their **Shelf** and **Hidden** items, so a switch moves nothing in the Menu bar.
_Avoid_: Profile, preset, layout, space

**Bartop switcher**:
The overlay of **Bartop** cards used to pick the next **Bartop**, held open like the app switcher.
_Avoid_: HUD, Bartop picker, carousel

**Hidden**:
The place for **Menu bar items** shown neither in the **Menu bar** nor on the **Shelf**; still reachable through search.
_Avoid_: Always-hidden section, trash

**Linked items**:
**Menu bar items** of the same app that must share one place, because the system cannot separate them.
_Avoid_: Grouped items, siblings
