# Semantic search and related notes

Onyx can find notes by meaning, not only by the words they share. Everything runs on your Mac, using Apple's built-in English word embeddings together with a stemmed word index of the vault. Nothing is sent anywhere, and there are no API keys or models to download.

## Search by meaning

<kbd>⇧⌘F</kbd> opens vault search. Under the search field, **Text** is the usual search; **Meaning** ranks notes by how close they are to the idea you describe, even when they don't use your words. Each result shows the passage that best matches. **Search by Meaning** in the command palette and the View menu opens search with Meaning selected.

Meaning search also matches close forms of a word, so "sycophantic" finds notes about "sycophancy", and gives extra weight to the rare words in a query, since those usually carry the topic.

## Related notes

The Links sidebar, beside Backlinks and Unlinked Mentions, has a **Related Notes** section. It lists up to eight notes that are closest in meaning to the open note, leaving out the note itself and notes already connected to it by a link, backlink, `partOf`, or `related` field. Click a row to open it.

## The index

The meaning index is built in the background after a vault opens, so it never slows down opening the vault or typing. It is kept in `~/Library/Caches/Onyx/`, never in the vault, and reused the next time the vault opens. When notes change, only the changed notes are read again.

If the system word embeddings aren't available, Onyx falls back to the word index alone, so search by meaning still works.
