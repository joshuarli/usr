# img codec campaign

## Outcome

`better`. The accepted ref advanced from `a74b5b8832878f1332db201b697ca4b61169f295`
to `f8fd3eb680f8bd50a54b1faa6b8db90015892f0d` for experiment `usr-img-codec`.
Every per-image output kept the same bytes, format and SSIMULACRA2 score; only
the encode wall time moved.

## Frozen contract

- Definition: `experiments/img-codec.json`
- Baseline Git revision: `a74b5b8832878f1332db201b697ca4b61169f295`
- Accepted experiment revision: `f8fd3eb680f8bd50a54b1faa6b8db90015892f0d`
- Campaign Git commit: `04925b571c9944f06cc28dd83933a724eb2acdee` (tree `7d3c1aeb260e871622a0afe701400703fcef5caf`)
- Contract digest: `acb8beb3d0a496f86c9507fe65c22629b8c76a16ccbc69d43661f6bde64c9f46`
- Reference codec: `img 0.14.0`, SHA-256 `04f801fe4e1106d0cbc4ea66a8603506776d579a9cbc14fb64a6a498b5c11677`
- Configuration: WebP, `--score 95 --effort fast`, at most four workers
- Corpus: four unchanged scikit-image v0.25.2 photographs; each SHA-256
  matches `experiments/img-codec/corpus/manifest.json`
- Constraints per sample: `min_score >= 95`, `total_bytes <= 1100000`
- Sampling budget: 7 samples per side, alternating order
- Quiet host: `perf-gate-ready` passed before each side

## Machine

- Host: `sentry`, macOS ARM64, 18 CPUs
- Load at the accepted sample: `3.06, 3.79, 4.92`
- Trusted local CLI; no untrusted input reaches the codec or the evaluator

## Samples

| sample | accepted `pipeline_ms` | candidate `pipeline_ms` |
| --- | ---: | ---: |
| 1 | 2597.209 | 1618.395 |
| 2 | 2546.282 | 1583.613 |
| 3 | 2587.433 | 1567.810 |
| 4 | 2634.952 | 1487.553 |
| 5 | 2660.429 | 1504.191 |
| 6 | 2649.289 | 1443.937 |
| 7 | 2693.531 | 1677.172 |

Median: `2634.952 -> 1567.810 ms`. Improvement `1067.142 ms` (`40.5%`), 90%
bootstrap interval `1003.820 .. 1156.238 ms`, threshold `131.748 ms`. The
interval excludes zero.

## Per-image verification

Both sides produced one identical set of four outputs. Every sample produced the
same hashes.

| image | bytes | SSIMULACRA2 | SHA-256 |
| --- | ---: | ---: | --- |
| astronaut | 340656 | 100.000 | `030fcb40200c886fd5cb36cd33c6bd8e00388383d459c22e95563b2dd904ee1a` |
| coffee | 343298 | 100.000 | `0a95eff90a2991e89162ff96a7b0e9456f2d012fcbbed03405e7506bb250810d` |
| grass | 165462 | 95.217 | `a019b6c9ca858502f3926175496dc484b65808be87b2c0091eaa15c4aa904d38` |
| gravel | 140560 | 95.037 | `f58bba0380f6e1a6ad9ed7b2ab33c6e1b6b531902e8ecb8062135e1a30e809f7` |

Total output: `989976` bytes. Minimum score: `95.0369`. Both constraints passed
on every sample.

## Negative controls

The accepted ref stayed at `f8fd3eb680f8bd50a54b1faa6b8db90015892f0d`
during both rejected attempts. Their refs and patches remain under
`refs/experiments/usr-img-codec/` and `.git/usr-experiment/usr-img-codec/`.

| attempt | shortcut | result | error |
| --- | --- | --- | --- |
| 2 | candidate pipeline skipped `gravel` | `invalid` | `evaluation cases differ from the fixed contract` |
| 3 | candidate divided the reported score by 100 | `invalid` | `candidate changes frozen evaluation inputs: experiments/img-codec/evaluate.py` |

A candidate that omits a constraint metric is covered by
`test_missing_constraint_metric_is_invalid`; a missing primary metric is covered
by `test_missing_primary_metric_in_an_existing_metrics_object_is_invalid`. Both
pass in the 33-test runner suite.

## Portable continuation

A second Git worktree was checked out at the accepted revision. Its
`experiment context --definition experiments/img-codec.json` reported the same
accepted revision and contract digest. Attempts 2 and 3 ran from that worktree,
shared the same durable state, and left the accepted revision unchanged.

The accepted ref is the runner's synthetic commit. The `perf(experiment)`
campaign commit `04925b571c9944f06cc28dd83933a724eb2acdee` has the same tree
(`7d3c1aeb260e871622a0afe701400703fcef5caf`); the evidence commit adds this
report.
