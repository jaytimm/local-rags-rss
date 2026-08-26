run_3dl_feeds <- function(outlets, supplied_feeds, timeout = 12, cores = 1L,
                          limit = Inf, checkpoint_dir = "data-intermediate/cache",
                          batch_size = 25L, max_age_days = Inf) {
  outlets <- data.table::copy(outlets)
  supplied_feeds <- data.table::copy(supplied_feeds)
  if (is.finite(limit)) {
    keep <- head(outlets$source_record_id, as.integer(limit))
    outlets <- outlets[source_record_id %in% keep]
    supplied_feeds <- supplied_feeds[source_record_id %in% keep]
  }

  progress_message(
    "3DL flow starting: %d outlet records; %d supplied feed candidates",
    nrow(outlets), nrow(supplied_feeds)
  )
  supplied_validation <- validate_feeds_batched(
    supplied_feeds$feed_url,
    cache_path = file.path(checkpoint_dir, "feed_validation.csv"),
    timeout = timeout,
    cores = cores,
    batch_size = batch_size,
    max_age_days = max_age_days
  )
  validation_rows <- match(supplied_feeds$feed_url, supplied_validation$feed_url)
  validation_columns <- setdiff(names(supplied_validation), "feed_url")
  supplied_ledger <- cbind(
    supplied_feeds,
    supplied_validation[validation_rows, ..validation_columns]
  )
  confirmed <- unique(supplied_ledger[feed_is_usable(supplied_ledger), source_record_id])
  needs_discovery <- outlets[!source_record_id %in% confirmed & !is.na(homepage)]
  progress_message(
    "Supplied feeds finished: %d outlet records confirmed; %d proceed to discovery",
    length(confirmed), nrow(needs_discovery)
  )

  discovery <- discover_feeds_batched(
    needs_discovery$homepage,
    checks_path = file.path(checkpoint_dir, "homepage_checks.csv"),
    candidates_path = file.path(checkpoint_dir, "discovery_candidates.csv"),
    timeout = timeout,
    cores = cores,
    batch_size = batch_size,
    max_age_days = max_age_days
  )
  discovered_ledger <- validate_discovery_batched(
    discovery,
    cache_path = file.path(checkpoint_dir, "feed_validation.csv"),
    timeout = timeout,
    cores = cores,
    batch_size = batch_size,
    max_age_days = max_age_days
  )
  progress_message("3DL flow complete; assembling final ledgers")

  list(
    supplied_validation = supplied_ledger,
    homepage_checks = discovery$homepages,
    discovery_candidates = discovery$candidates,
    discovered_validation = discovered_ledger
  )
}

write_3dl_flow <- function(flow, output_dir = "data-intermediate") {
  dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)
  names <- c(
    supplied_validation = "supplied_feed_validation.csv",
    homepage_checks = "homepage_checks.csv",
    discovery_candidates = "discovery_candidates.csv",
    discovered_validation = "discovered_feed_validation.csv"
  )
  paths <- file.path(output_dir, unname(names))
  for (i in seq_along(names)) data.table::fwrite(flow[[names(names)[i]]], paths[i])
  paths
}
