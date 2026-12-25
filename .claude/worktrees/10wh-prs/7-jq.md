10WH (10x Win Hunt)

**Win: high (editor freeze). Risk: medium.**

The jq filter (`F` and `# @jq`) blocked every key until jq finished. It now runs in the background, shows "jq" with an hourglass in the winbar, and `<C-c>` stops it. jq itself is not faster.

| Body | Keys blocked | Slowed CPU (steady 20%) |
|---|---|---|
| 0.8 MB | 29.8 -> 2.0 ms | 208 -> 19.8 ms |
| 8 MB | 280 -> 2.2 ms | 1641 -> 10.6 ms |

Drawing the filtered result still takes time afterwards. A stopped or replaced filter keeps the previous result; `# @jq` still finishes before the next request starts. `M.jq` now takes a callback.
