# img codec experiment

This consumer measures the installed `img` CLI on a frozen four-photo corpus.
It exercises the experiment runner with a noisy external codec, per-image
fidelity, a size bound and a quiet-host gate.

## Contract

- `config.json` pins the reference codec: `img` 0.14.0, WebP output, SSIMULACRA2
  target 95, `--effort fast`, and at most four bounded workers.
- `corpus/` holds the four unchanged scikit-image v0.25.2 photographs. The
  manifest records dimensions, SHA-256, license and source for each.
- `evaluate.py` verifies the corpus hashes and the `img` version, runs the
  candidate `pipeline.py`, scores every output with `img compare`, and reports
  per-image bytes, fidelity, hash and format. It emits `pipeline_ms`,
  `total_bytes` and `min_score`; a missing case or metric is left out so the
  runner rejects it.
- `host.py` refuses a busy host through `perf-gate-ready`, with a load-average
  fallback.
- `pipeline.py` is the implementation under test. It is deliberately not in
  `contract.paths`; the evaluator, config, corpus and definition are.

The definition is [`../img-codec.json`](../img-codec.json). Its constraints are
SSIMULACRA2 `min_score >= 95` and `total_bytes <= 1100000` on every sample.

## Running

```sh
experiment init experiments/img-codec.json
experiment run --definition experiments/img-codec.json --hypothesis "batch the corpus with bounded workers"
experiment context --definition experiments/img-codec.json
```

The accepted baseline is the per-image pipeline. The campaign candidate replaces
it with one bounded `img convert` invocation. Both sides use the same pinned
codec configuration, so the output bytes and scores must stay identical while
the encode wall time falls.

## Corpus provenance

The four photographs are unchanged files from scikit-image v0.25.2, copied from
the `img` repository's development corpus. Astronaut is the NASA Eileen Collins
portrait identified there as public domain. Coffee is Rachel Michetti's CC0
photograph, courtesy of Pikolo Espresso Bar. Grass is linolafett's CC0
photograph, cropped and converted to grayscale by scikit-image. Gravel is
CC0Textures' CC0 photograph, cropped and converted to grayscale by scikit-image.
These documented transformations precede acquisition by the `img` repository.
No identity endorsement or publicity right is asserted for the NASA portrait.

## Evidence

The accepted and rejected outcomes, source revisions, evaluation identity,
machine, individual samples and constraints are recorded in
[`campaign.md`](campaign.md) after each run. The runner retains the durable
`result.json`, per-sample stdout/stderr and candidate patches under the
repository's shared Git common directory.
