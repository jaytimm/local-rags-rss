invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

at <- as.POSIXct(c(
  "2026-08-25 00:00:00",
  "2026-08-26 00:00:00",
  "2026-08-27 00:00:00"
), tz = "UTC")
history <- data.table::data.table(
  feed_url = c("https://a.example/feed", "https://b.example/feed"),
  checked_at = at[1:2],
  validation_status = c("valid", "request_error"),
  freshness = c("active", NA_character_),
  usable = c(TRUE, FALSE)
)
current <- data.table::data.table(
  feed_url = c(
    "https://a.example/feed",
    "https://b.example/feed",
    "https://c.example/feed"
  ),
  checked_at = rep(at[3], 3L),
  validation_status = c("request_error", "request_error", "valid"),
  freshness = c(NA_character_, NA_character_, "active"),
  usable = c(FALSE, FALSE, TRUE)
)

result <- classify_feed_rot(current, history, persistent_after = 2L)
latest <- result$latest
stopifnot(
  latest[feed_url == "https://a.example/feed", failure_streak] == 1L,
  latest[feed_url == "https://b.example/feed", failure_streak] == 2L,
  latest[feed_url == "https://c.example/feed", failure_streak] == 0L,
  !latest[feed_url == "https://a.example/feed", persistent_failure],
  latest[feed_url == "https://b.example/feed", persistent_failure],
  !latest[feed_url == "https://c.example/feed", persistent_failure]
)

seed <- seed_feed_rot_history(data.table::data.table(
  feed_url = "https://seed.example/feed",
  checked_at = "2026-08-26T12:00:00Z",
  feed_type = "rss",
  feed_title = "Seed",
  latest_item_at = "2026-08-26T11:00:00Z",
  freshness = "active"
))
stopifnot(nrow(seed) == 1L, isTRUE(seed$usable[[1L]]))

message("PASS: feed rot classification")
