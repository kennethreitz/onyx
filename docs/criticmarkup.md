# CriticMarkup

Proposed edits live in the note as plain text. The reader draws them; Accept and Reject rewrite the source. Agents and co-authors can suggest a change without touching the words you keep.

| Markup | Meaning | Accept | Reject |
| --- | --- | --- | --- |
| `{++added++}` | Insertion | keep the text | drop it |
| `{--removed--}` | Deletion | drop the text | keep it |
| `{~~old~>new~~}` | Substitution | keep the new | keep the old |
| `{==marked==}` | Review mark | keep the text | keep the text |
| `{>>comment<<}` | Comment | remove | remove |

A comment may cling to another span: `{==this claim==}{>>check the source<<}`. Accept or Reject then clears both the mark and the note.

Obsidian’s highlighter (`==like this==`, without braces) is unchanged. CriticMarkup’s mark uses the braces.

## In the reader

Additions wash green, deletions strike through in muted ink, substitutions show both, and comments sit as a quiet italic note. Hover a span for **Accept** and **Reject**. <kbd>⌘Z</kbd> / <kbd>⇧⌘Z</kbd> undo and redo the rewrite while you stay in reading view (the same path as linking an unlinked mention).

Print and hover-card previews show the markup without the buttons.

## Review CriticMarkup

**Review CriticMarkup** (<kbd>⇧⌘C</kbd>, also View and the command palette) opens a list of every proposal in the open note. Each row has Accept and Reject; ↑↓ selects, ↩ or A accepts, R rejects, Esc closes. Selecting a row scrolls the note to that span. When nothing is left, the list says so.

## In the editor

The Format menu and the command palette offer Suggest Addition, Suggest Deletion, Suggest Substitution, Mark for Review, and Add Review Comment. They wrap the selection (or insert an empty pair). Markers stay faint; the content takes the wash.

Fenced code, inline code, `%%comments%%`, and frontmatter are left alone.
A proposal can itself contain inline code, links, or several Markdown blocks.
Mismatched delimiters, such as `{~~old~>new++}`, remain literal and do not consume the proposals that follow.

## With agents

Ask an agent to propose an edit as CriticMarkup instead of rewriting the file. You read the suggestion on the page, then Accept or Reject. The note stays yours.
