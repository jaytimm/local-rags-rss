# Local Rags RSS: project handoff

Public framing (upstream credit, contribution, headline numbers, build
commands) lives in [`README.md`](README.md). This file is the maintainer
reference: workflow detail, review queue, retention, extraction checklist, and
integration notes.

The project is best maintained as a small standalone data repository.
`textpress` should consume a pinned release of the result without owning the
acquisition pipeline.

## Output schema note

`output/local_rags_rss.csv` is one row per selected unique feed URL. Its 25
fields retain source provenance, canonical outlet identity, aliases, state
region and division, county geography, 2023 Rural-Urban Continuum Code and metro
status, publisher homepage, feed type and title, discovery method, freshness and
check dates, covered outlets, and selection status. A feed shared by several
reconciled outlets is represented once, with coverage retained in the row.

Directories assessed and dropped during development (50states,
Wikipedia-derived lists, USNPL, w3newspapers) did not justify a second
ingestion system; their experimental import code was removed.

## Implemented workflow

Run commands from the repository root.

### 1. Ingest the 3DL snapshot

```sh
Rscript scripts/run-stage1.R
```

This downloads the configured `json.gz` snapshot from `config/sources.csv`,
filters it to newspaper records, normalizes outlet metadata, and preserves the
RSS arrays supplied by 3DL as unverified candidates. It writes:

- `data-intermediate/source_outlets.csv`
- `data-intermediate/feed_candidates.csv`

An existing snapshot path may instead be supplied as the first argument to
`run-stage1.R`.

### 2. Validate supplied feeds and discover replacements

```sh
Rscript scripts/run-3dl-feeds.R --cores=4 --timeout=12 --batch-size=25
```

For each outlet, the flow first validates the feed URLs supplied by 3DL. Outlets
without a usable supplied feed proceed to publisher-homepage discovery. The
discovery code checks HTML feed declarations and a configured set of common RSS
paths, then validates every discovered candidate.

The work is batched and checkpointed under `data-intermediate/cache/`. A stopped
run can resume without repeating completed requests. By default, all cached
checks are reused. Passing `--max-age-days=30`, for example, rechecks entries
older than 30 days. `--limit=N` is available for development runs.

The completed ledgers are:

- `data-intermediate/supplied_feed_validation.csv`
- `data-intermediate/homepage_checks.csv`
- `data-intermediate/discovery_candidates.csv`
- `data-intermediate/discovered_feed_validation.csv`

### 3. Reconcile outlets and build the canonical table

```sh
Rscript scripts/build-canonical.R
```

This stage reconciles duplicate outlet identities, assembles all technically
usable outlet/feed pairs, applies `config/feed_overrides.csv`, scores canonical
candidates, and writes:

- `output/local_rags_rss.csv`, the sole published resource;
- `data-intermediate/local_rags_rss_all_feeds.csv`, the usable pair ledger;
- `data-intermediate/reconciled_outlets.csv`, the reconciled outlet table;
- `data-intermediate/reconciliation_review.csv`, unresolved mappings; and
- `data-intermediate/feed_audit.csv`, the full selection audit.

The intermediate audit and review files are deliberately ignored by Git and
may be deleted after a completed build. They can be regenerated from the
normalized inputs, validation ledgers, and override table.

### 4. Review ambiguous mappings when desired

Unresolved identity cases are excluded rather than silently promoted. Evidence
can be refreshed without downloading article bodies:

```sh
Rscript scripts/collect-review-evidence.R --cores=4 --timeout=10 --batch-size=25
```

This gathers feed titles, recent item titles, and publisher-homepage metadata
into a review workbench. Decisions that should affect future builds belong in
`config/feed_overrides.csv`, not in a generated review table.

A reproducible optional LLM-review path is implemented with `ellmer`:

```sh
Rscript scripts/run-llm-review.R --limit=5
Rscript scripts/run-llm-review.R
Rscript scripts/apply-llm-approvals.R
Rscript scripts/build-canonical.R
```

The review uses pinned model `gpt-5-mini-2025-08-07`, prompt version
`local-rags-review-v1`, a structured schema, evidence hashes, and bounded
retry/backoff. It reads `OPENAI_API_KEY` from the environment and never stores
the key. Article bodies are not sent. Section feeds are explicitly considered
valid, and generated recommendations never alter the resource automatically.

The completed review covered 387 substantive mappings. Of these, 193 were
high-confidence approvals, producing 114 net-new unique canonical feeds. Those
approvals are now durable rows in `config/feed_overrides.csv`, including model,
prompt version, reason, and date. LLM rejections were not bulk-applied. The
generated LLM result/cache was removed during cleanup because the accepted
decisions are already preserved; rerunning the review from scratch will make
new API calls.

## Current unresolved queue

After applying the accepted decisions, 317 outlet/feed mappings remained out of
the public table:

- 191 feed-title identity mismatches;
- 123 aliases of a feed already selected for another reconciled outlet; and
- 3 cross-domain redirects without sufficient identity evidence.

The 123 shared-feed aliases are structurally understood and need no publication
change. Further human review would therefore focus on at most 194 identity or
redirect cases. The current resource intentionally stops here; these unresolved
rows are not required for an initial release.

## Repository contents and retention

The standalone repository should track:

```text
config/             upstream registry, discovery paths, durable decisions
R/                  ingestion, validation, discovery, reconciliation, review
scripts/            command-line pipeline stages
tests/              executable checks
output/             the released nationwide CSV
README.md            public framing, credit, build, and layout
PROJECT.md           implementation detail and maintainer handoff
```

`config/feed_overrides.csv` is essential source data, not a disposable result.
It captures the reviewed judgments that cannot be recreated by HTTP validation
alone.

The following are working data and should remain ignored:

```text
data-raw/            downloaded upstream snapshots (created by run-stage1.R)
data-intermediate/   normalized inputs, HTTP caches, ledgers, audits, review data
```

The HTTP caches are worth keeping locally because they make resumption and
refreshes much faster, but they do not belong in release artifacts. Generated
audits and review tables can be removed between completed runs. The cleaned
working project retains the expensive network caches and normalized build
inputs, but not the disposable audit/review outputs.

## Tests

The current checks are executable R scripts:

```sh
Rscript tests/test-stage1.R
Rscript tests/test-feed-functions.R
Rscript tests/test-reconciliation.R
Rscript tests/test-llm-review.R
```

The stage-one test requires `THREEDLNEWS_FILE` to point to a local 3DLNews
`json.gz` snapshot. The other tests run without downloading that snapshot. At
the time of this handoff, all applicable tests pass.

## Recommended standalone-repository work

The pipeline and data product already work. Extraction into a new repository
should mainly add ordinary project infrastructure:

1. ~~move this directory to its own Git repository~~ (done: `packages/local-rags-rss`);
2. choose a repository name and license for this project's code and data;
3. update the HTTP user-agent URL, which currently points at the `textpress`
   repository;
4. declare and lock R dependencies, likely with a small `DESCRIPTION` or
   `renv.lock`;
5. add CI for the network-free tests;
6. version releases of `output/local_rags_rss.csv`; and
7. publish release metadata alongside the CSV: build date, row count, upstream
   URL/version, validation date, pipeline commit, and SHA-256 checksum.

Public README framing and upstream credit are already in place.

Do not use a Git submodule to connect this resource to `textpress`. A small
versioned release asset is a cleaner boundary.

## Proposed `textpress` integration

`textpress` should consume a deliberately pinned release, never an unversioned
"latest" URL. A package-side `data-raw` script can:

1. download the selected `local_rags_rss.csv` release;
2. verify its recorded SHA-256 checksum;
3. validate the expected 25-column schema and unique `feed_url` key;
4. save a package data object such as `local_rags_rss`; and
5. document the source release and snapshot date.

Package users would then receive an offline directory through
`data(local_rags_rss, package = "textpress")`, filter it by geography or outlet,
and pass selected URLs to `fetch_rss()`. Updating the bundled directory would be
an explicit package-maintainer action rather than a network call at package run
time.

## Future maintenance: feed rot

The existing full flow can refresh cached validations with
`--max-age-days`, but it is heavier than necessary for routine maintenance.
`scripts/check-feed-rot.R` provides a separate rot-check command. It:

1. reads the currently published feed URLs;
2. validates only those URLs;
3. records HTTP status, usability, freshness, latest item date, and check time;
4. preserves previous observations so transient failures are distinguishable
   from persistent rot; and
5. sends persistently failing feeds back through homepage discovery and records
   usable replacement candidates without changing the canonical resource.

This lightweight check can run periodically. A less frequent full 3DL refresh
can then discover upstream additions, removals, and renamed outlets. Keeping
routine rot monitoring separate from full source reconciliation will make
maintenance faster, cheaper, and easier to understand.

```sh
Rscript scripts/check-feed-rot.R --cores=4 --persistent-after=2
```

The observation history and latest, persistent-failure, and replacement tables
are written under `data-intermediate/`. A single failure remains visible but is
not treated as persistent by default.
