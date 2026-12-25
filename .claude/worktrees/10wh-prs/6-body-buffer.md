10WH (10x Win Hunt)

**Win: medium. Risk: medium.**

Returning to a big JSON body rewrote it and rebuilt every fold. Body and all now keep their own buffer.

| Body | H to B | B to H |
|---|---|---|
| 0.8 MB | 26.3 -> 1.8 ms | 11.7 -> 3.3 ms |
| 8 MB | 252 -> 11.7 ms | 94 -> 42 ms |
| 40 MB | 1417 -> 53.5 ms | 501 -> 351 ms |

A round trip gains 5-7x; history steps gain nothing. **Every other view moves to a buffer named `pollen://response/view`**, which can break configs that look up `pollen://response`.

Conflicts with the undo PR in `open_ui`: put its `undolevels` line in `new_buf`. Not checked: a real terminal UI, treesitter, Neovim 0.12.
