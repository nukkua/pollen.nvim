10WH (10x Win Hunt)

**Win: high (memory only, no speed gain). Risk: low.**

The read-only response buffer kept every body it had shown in its undo history. Undo is now off for that buffer.

| Scenario | RSS before | RSS after |
|---|---|---|
| 50 H/B round trips, 0.8 MB | 35 -> 227 MB | 35 -> 36 MB |
| 50 H/B round trips, 8.3 MB | 196 -> 2121 MB | 196 -> 201 MB |
| 50 responses of 0.8 MB | 15 -> 479 MB | 15 -> 289 MB |

History still holds every body. Not checked: a real terminal UI, old devices.
