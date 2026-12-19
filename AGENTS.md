# Agent instructions

## Comments

Use comments extremely sparingly. Most comments should be at the request of the user. When something warrants a comment, keep it to one or two lines: what the code does and why it's necessary. No background narrative, no replaying the investigation or failure mode, nothing a test name or the commit message already says. Applies to specs too. If a comment needs a paragraph, make the code clearer instead.

## Testing

Test on Debug builds only. Never drive Nimb through the Accessibility API — drive it only with a custom vimrc.

For measurements, set `defaults write foxacid7cd.NimbDebug rendersWhileHidden -bool true` and delete it afterwards. Nimb then keeps rendering while covered or minimized, so the user can keep working. On-screen pacing (present-interval, flush-to-present) is only valid while the window is visible: covered, the compositor drops frames; minimized, it also throttles drawables.
