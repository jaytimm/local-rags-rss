invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

required <- c(
  "data-intermediate/source_outlets.csv",
  "data-intermediate/homepage_checks.csv",
  "data-intermediate/supplied_feed_validation.csv",
  "data-intermediate/discovered_feed_validation.csv"
)
if (!all(file.exists(required))) {
  message("SKIP: completed 3DL ledgers are not present")
  quit(status = 0L)
}

resource <- build_canonical_resource(
  data.table::fread(required[[1L]]),
  data.table::fread(required[[2L]]),
  data.table::fread(required[[3L]]),
  data.table::fread(required[[4L]]),
  data.table::fread("config/feed_overrides.csv")
)
stopifnot(
  !anyDuplicated(resource$outlets$outlet_id),
  !anyDuplicated(resource$canonical$outlet_id),
  !anyDuplicated(resource$canonical$canonical_feed_url),
  all(resource$canonical$canonical_feed_url %in% resource$all_feeds$canonical_feed_url),
  all(resource$canonical$selection_status %in% c(
    "automatic", "automatic_shared_feed", "manual_canonical", "manual_approved"
  )),
  all(resource$canonical$scope != "comments"),
  all(resource$canonical$identity_check != "mismatch" |
    resource$canonical$override_decision == "approve"),
  all(!is.na(resource$canonical$feed_type) & nzchar(resource$canonical$feed_type)),
  all(grepl("^https?://", resource$canonical$homepage)),
  all(grepl("^https?://", resource$canonical$canonical_feed_url)),
  all(resource$canonical$covered_outlet_count >= 1L),
  all(!(resource$canonical$redirect_check == "different_host" &
    resource$canonical$identity_check != "match") |
    resource$canonical$override_decision == "approve"),
  all(resource$canonical$freshness %in% c("active", "quiet", "unknown"))
)
public <- format_public_canonical(resource$canonical)
stopifnot(
  identical(names(public), c(
    "source_id", "outlet_id", "outlet", "outlet_aliases", "state",
    "state_abbr", "county", "fips", "homepage", "feed_url", "feed_type",
    "feed_title", "discovery_method", "freshness", "latest_item_at",
    "checked_at", "source_record_ids", "3dl_source_lists",
    "covered_outlet_count", "covered_outlets", "selection_status"
  )),
  nrow(public) == nrow(resource$canonical),
  !anyDuplicated(public$feed_url),
  identical(unique(public$source_id), "3dlnews")
)
message("PASS: outlet reconciliation and canonical feed selection")
