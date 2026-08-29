invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

bad <- validate_feeds(c("not-a-url", "https://example.invalid/feed"), timeout = 1)
stopifnot(
  nrow(bad) == 2L,
  identical(bad$validation_status[[1L]], "invalid_url"),
  identical(bad$validation_status[[2L]], "request_error"),
  !is.na(bad$error[[1L]]),
  !is.na(bad$error[[2L]])
)

empty <- discover_feeds(character())
stopifnot(is.list(empty), !nrow(empty$homepages), !nrow(empty$candidates))

cache <- data.table::data.table(
  feed_url = c("fresh", "old"),
  checked_at = as.POSIXct(c(Sys.time(), Sys.time() - 40 * 86400), tz = "UTC")
)
stopifnot(
  setequal(fresh_cache_keys(cache, "feed_url"), c("fresh", "old")),
  identical(fresh_cache_keys(cache, "feed_url", max_age_days = 30), "fresh"),
  !length(fresh_cache_keys(cache[, checked_at := NULL], "feed_url", max_age_days = 30))
)

message("PASS: feed validation and discovery edge cases")
