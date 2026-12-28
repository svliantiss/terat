# Flywheel baseline — 2026-12-28

Collected with the production Zevo gateway (`eb5da74`), `fast-acp` `758c4da`,
and this terat change over `da0cd8b`, on node `svlbox`, agent `fast-acp`
(configured model `deepseek-v4.1-flash`). All six representative tasks passed
their quality checks.

```sh
test/flywheel-bench.py --node svlbox --agent fast-acp
```

Raw report: `research.local/bench/flywheel/20261228T175113.{json,md}` (legacy
private retention; `latest.json`/`latest.md` are the same run).

| task | ok | runner ms | task wall ms | model calls | tool calls | prompt | cached | completion | files |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| read-only | yes | 5921.8 | 4357 | 2 | 1 | 1691 | 0 | 48 | 0 |
| multi-file | yes | 15647.8 | 14020 | 5 | 4 | 14411 | 9728 | 515 | 3 |
| debug | yes | 21319.1 | 19170 | 6 | 5 | 18954 | 13568 | 803 | 2 |
| review | yes | 8518.0 | 6694 | 2 | 1 | 1713 | 768 | 168 | 0 |
| long-context | yes | 7149.2 | 5770 | 2 | 1 | 1723 | 0 | 60 | 0 |
| concurrent-1 | yes | 8792.2 | 11038 | 3 | 1 | 2469 | 256 | 205 | 0 |

Totals: 6/6 passed, 20 model calls, 13 tool calls, 40,961 prompt tokens
(24,320 cached), 1,799 completion tokens, 0 retries. The concurrent task ran
two independent worktrees and its children's usage sums to the row.

## Exact attribution reconciliation

Production Zevo (`request_events` + `lane_events` + `proxy_events`) was queried
per task id (including the two concurrent children):

- 7/7 task ids matched the task `usage.json` model calls and
  prompt/cached/completion token sums exactly;
- 7/7 requests captured `proxy_request_id` and joined exactly to the proxy's
  `proxy_events.request_id`; 0 proxy rows unmatched;
- task, session, parent session, harness (`flywheel-bench`), node (`svlbox`),
  model, trace id and authorized key id/tail were present on the request and
  lane rows.

The `concurrent` row's runner wall clock is lower than its task wall sum because
its two worktrees ran in parallel. No worktrees or branches were removed.
