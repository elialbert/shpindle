# Readium EPUB link navigation history

Each open book session has a Back stack and a Forward stack in memory, capped at
50 full Readium locators each. A new tracked jump captures the current locator
before moving and commits it to Back on success, clearing Forward. Back and
Forward restore the saved locator, including its resource progression, then
put the location just left on the opposite stack. Each stack drops its oldest
entry at capacity.

Track Readium internal links (including footnotes and same-resource anchors)
and Contents rows. Track committed scrubber moves that change the spine
resource (the chapter boundary for this purpose, owner may flip). Page turns
and scrubber previews leave the stacks alone. Search, bookmarks and other
programmatic jumps leave them alone (owner may flip). External links keep
Readium's existing behavior.

Show small theme-colored Back and Forward pills above the bottom reader chrome,
with a pill present only when its stack has entries. They hide with the chrome
and use the usual center tap to reappear. Placement and styling are owner may
flip.

Closing the book clears both stacks; reopening resumes the usual saved reading
position with empty history. Persistence across opens is owner may flip.
An empty stack does nothing. Failed jumps leave history intact. History replay
discards entries whose resource is absent and tries the next entry. Ignore
overlapping history operations and avoid recording an identical locator
(owner may flip).
