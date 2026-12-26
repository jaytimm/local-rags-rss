# Feed health: two-step check of the published catalog.
#
#   feeds <- check_feeds(catalog)   # step 1: is the feed alive and posting?
#   text  <- check_text(feeds)      # step 2: can we get article text?
#
# Requests fan out across many unrelated hosts, so I/O-bound parallelism well
# above the physical core count is safe.

#' Classify feed status from validation results
#' @noRd
feed_health_status <- function(validation_status, latest_item_at,
                               checked_at) {
  age <- as.numeric(difftime(checked_at, latest_item_at, units = "days"))
  data.table::fcase(
    validation_status != "valid", "broken",
    is.na(age), "stale",
    age <= 7, "live",
    age <= 30, "slow",
    default = "stale"
  )
}

#' Step 1: check that each feed responds, parses, and is posting
#'
#' @param catalog Data frame with a `feed_url` column (the published resource).
#' @param cores Parallel workers (default 16).
#' @param timeout Per-request timeout in seconds.
#' @return data.table, one row per feed: catalog columns plus `status`
#'   (live/slow/stale/broken), `http_status`, `item_count`,
#'   `latest_item_at`, `error`, `checked_at`.
check_feeds <- function(catalog, cores = 16L, timeout = 12) {
  catalog <- data.table::as.data.table(catalog)
  if (!"feed_url" %in% names(catalog)) {
    stop("`catalog` must contain a `feed_url` column.", call. = FALSE)
  }
  v <- validate_feeds(catalog$feed_url, timeout = timeout, cores = cores)
  v[, status := feed_health_status(validation_status, latest_item_at,
                                   checked_at)]
  v <- v[, .(feed_url, status, http_status, item_count,
             latest_item_at, error, checked_at)]

  keep <- setdiff(names(catalog),
                  c(names(v), "freshness", "latest_item_at", "checked_at"))
  out <- cbind(catalog[match(v$feed_url, feed_url), ..keep], v)
  data.table::setcolorder(out, c("feed_url", keep))
  out[]
}

#' Step 2: check whether recent articles yield usable body text
#'
#' Samples recent items from live and slow feeds and scrapes them with
#' textpress. An article counts as having text when its scraped body reaches
#' `min_words`.
#'
#' @param feeds Output of `check_feeds()`.
#' @param n_per_feed Articles sampled per feed.
#' @param min_words Word threshold for "text available".
#' @param cores Parallel workers (default 16).
#' @return A list:
#'   `feeds`: input with `n_tried`, `n_text`, `text_rate`, `median_words`
#'     (`NA` for feeds not checked: stale/broken).
#'   `items`: every RSS item pulled (title, url, published_at, author,
#'     description, ...), with `sampled`, `words`, `has_text` for the
#'     scraped subset.
check_text <- function(feeds, n_per_feed = 3L, min_words = 150L,
                       cores = 16L) {
  feeds <- data.table::copy(data.table::as.data.table(feeds))
  targets <- feeds[status %in% c("live", "slow"), feed_url]

  items <- suppressWarnings(textpress::fetch_rss(targets, cores = cores))
  items <- items[order(feed_url, -as.numeric(as.POSIXct(published_at,
                                                         tz = "UTC")))]
  items <- unique(items, by = "url")
  sample <- items[, head(.SD, n_per_feed), by = feed_url][, .(url, feed_url)]

  scraped <- suppressWarnings(textpress::read_urls(sample$url, cores = cores))
  words <- scraped$text[, .(words = sum(lengths(strsplit(trimws(text),
                                                         "\\s+")))),
                        by = url]
  sample <- merge(sample, words, by = "url", all.x = TRUE)
  sample[is.na(words), words := 0L]

  per_feed <- sample[, .(
    n_tried = .N,
    n_text = sum(words >= min_words),
    median_words = as.numeric(stats::median(words))
  ), by = feed_url]
  per_feed[, text_rate := n_text / n_tried]

  out <- merge(feeds, per_feed, by = "feed_url", all.x = TRUE, sort = FALSE)
  out[feed_url %in% targets & is.na(n_tried),
      `:=`(n_tried = 0L, n_text = 0L)]
  items <- merge(items, sample[, .(url, words)], by = "url", all.x = TRUE,
                 sort = FALSE)
  items[, `:=`(sampled = !is.na(words), has_text = words >= min_words)]
  items[, doc_id := NULL]

  list(feeds = out[], items = items[])
}
