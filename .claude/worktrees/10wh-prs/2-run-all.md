10WH (10x Win Hunt)

**Win: high (editor freeze). Risk: low.**

`:Pollen all` formatted and rendered every response although the next request replaced it at once. Now only the last or failed one is rendered. Freeze = sum of main-loop gaps over 16 ms.

| Scenario | Total | Freeze |
|---|---|---|
| 20 x 0.8 MB | 2134 -> 303 ms | 1909 -> 65 ms |
| 5 x 8 MB | 5040 -> 1247 ms | 4895 -> 1085 ms |
| 200 tiny | 2511 -> 1772 ms | none |
| 20 x 0.8 MB, 10 Mbit/s, 100 ms latency | 17214 -> 15531 ms | 1893 -> 95 ms |
| Connection dropped on request 10 of 20 | 909 -> 134 ms | 799 -> 0 ms |

Requests with post scripts still render once each. Not checked: a real terminal UI, old devices.
