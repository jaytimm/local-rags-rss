invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

progress_message("Reading completed 3DL ledgers")
resource <- build_canonical_resource(
  outlets = data.table::fread("data-intermediate/source_outlets.csv"),
  homepage_checks = data.table::fread("data-intermediate/homepage_checks.csv"),
  supplied = data.table::fread("data-intermediate/supplied_feed_validation.csv"),
  discovered = data.table::fread("data-intermediate/discovered_feed_validation.csv"),
  overrides = data.table::fread("config/feed_overrides.csv")
)
paths <- write_canonical_resource(resource)

progress_message(
  "Canonical resource built: %d reconciled outlets; %d canonical feeds; %d usable outlet/feed pairs; %d review rows",
  nrow(resource$outlets), nrow(resource$canonical),
  nrow(resource$all_feeds), nrow(resource$review)
)
cat(paste(paths, collapse = "\n"), "\n")
