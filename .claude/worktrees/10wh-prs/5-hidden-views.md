10WH (10x Win Hunt)

**Win: medium (depends on the view used). Risk: low.**

The JSON body was decoded and formatted even in views that do not show it. Median ms for a new response:

| View | 0.8 MB | 8.5 MB | 43.5 MB | 0.8 MB, 20% CPU |
|---|---|---|---|---|
| Headers | 42 -> 0.5 | 502 -> 0.6 | 2887 -> 0.5 | 202 -> 0.5 |
| Stats | 43 -> 2.4 | 511 -> 2.6 | 2496 -> 2.4 | 200 -> 2.5 |
| Types | 53 -> 11 | 645 -> 78 | 2907 -> 409 | 215 -> 90 |
| Then the first B | 27 -> 69 | 258 -> 951 | 1467 -> 4518 | 107 -> 390 |

The cost moves to the first body or all view; staying in the body view gains nothing. The stats view may get filetype `json` for a body labelled JSON that is not an object or array, until the body is opened.
