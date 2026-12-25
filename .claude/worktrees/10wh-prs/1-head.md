10WH (10x Win Hunt)

**Win: high. Risk: low.**

`-X HEAD` made curl wait for a body that never comes, then fail with error 18. HEAD without a body now passes `-I`.

| Scenario | Before | After |
|---|---|---|
| Keep-alive 5 s | 5019 ms, error | 9 ms, 200 |
| Keep-alive 20 s | 20012 ms, error | 8 ms, 200 |
| 100 ms latency | 5114 ms, error | 110 ms, 200 |
| Redirect (`# @curl-location`) | 5013 ms, error | 9 ms, 200 |
| Dropped connection | 9 ms, error 52 | 9 ms, error 52 |

HEAD with a body (curl refuses `-I` there) now stops at the headers: 6018 ms and an error -> 17 ms, 200. It still waits if the response has no Content-Length, or one of 1. Not checked: HTTPS, HTTP/2 and 3, older curl, `# @curl-data` with HEAD.
