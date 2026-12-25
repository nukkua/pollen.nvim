10WH (10x Win Hunt)

**Win: medium. Risk: low.**

For bodies over 1 MiB curl sends `Expect: 100-continue` and waits 1 s if the server ignores it. The wait is now 50 ms; `# @curl-expect100-timeout N` overrides it.

| Scenario | Before | After |
|---|---|---|
| 1 MiB + 1, server ignores Expect | 1014 ms | 62 ms |
| 20 MB, same server | 1065 ms | 103 ms |
| 1.6 Mbit/s, 100 ms latency, ignores | 6350 ms | 5397 ms |
| Server answers 100 | 10 ms | 11 ms |
| Early 413, 20 MB | 38 ms | 41 ms |
| Dropped mid-upload (error shown) | 1040 ms | 96 ms |

A server that takes over 50 ms to reject has already received part of the body. Not checked: NTLM, HTTP/2 and 3, older curl.

Conflicts with the HEAD PR on one line: keep both.
