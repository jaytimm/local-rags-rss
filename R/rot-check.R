feed_rot_observation_columns <- function() {
  c(
    "feed_url", "final_url", "http_status", "content_type", "feed_type",
    "feed_title", "item_count", "article_link_count", "latest_item_at",
    "freshness", "validation_status", "error", "checked_at",
    "elapsed_seconds", "usable"
  )
}

seed_feed_rot_history <- function(resource) {
  resource <- data.table::as.data.table(resource)
  if (!nrow(resource)) return(data.table::data.table())
  if (!all(c("feed_url", "checked_at") %in% names(resource))) {
    return(data.table::data.table())
  }

  history <- data.table::data.table(
    feed_url = resource$feed_url,
    final_url = resource$feed_url,
    http_status = NA_integer_,
    content_type = NA_character_,
    feed_type = if ("feed_type" %in% names(resource)) resource$feed_type else NA_character_,
    feed_title = if ("feed_title" %in% names(resource)) resource$feed_title else NA_character_,
    item_count = NA_integer_,
    article_link_count = NA_integer_,
    latest_item_at = if ("latest_item_at" %in% names(resource)) resource$latest_item_at else NA_character_,
    freshness = if ("freshness" %in% names(resource)) resource$freshness else NA_character_,
    validation_status = "valid",
    error = NA_character_,
    checked_at = resource$checked_at,
    elapsed_seconds = NA_real_,
    usable = TRUE
  )
  history
}

classify_feed_rot <- function(current, history = data.table::data.table(),
                              persistent_after = 2L) {
  current <- data.table::copy(data.table::as.data.table(current))
  history <- data.table::copy(data.table::as.data.table(history))
  persistent_after <- as.integer(persistent_after)
  if (is.na(persistent_after) || persistent_after < 1L) {
    stop("`persistent_after` must be a positive integer.", call. = FALSE)
  }
  if (!all(c("feed_url", "checked_at") %in% names(current))) {
    stop("`current` must contain `feed_url` and `checked_at`.", call. = FALSE)
  }

  if (!"usable" %in% names(current)) {
    current[, usable := feed_is_usable(current)]
  }
  current[is.na(usable), usable := FALSE]
  current[, checked_at := as.POSIXct(checked_at, tz = "UTC")]

  if (nrow(history)) {
    if (!all(c("feed_url", "checked_at") %in% names(history))) {
      stop("`history` must contain `feed_url` and `checked_at`.", call. = FALSE)
    }
    if (!"usable" %in% names(history)) {
      history[, usable := feed_is_usable(history)]
    }
    history[is.na(usable), usable := FALSE]
    history[, checked_at := as.POSIXct(checked_at, tz = "UTC")]
  }

  columns <- feed_rot_observation_columns()
  for (column in setdiff(columns, names(current))) current[, (column) := NA]
  for (column in setdiff(columns, names(history))) history[, (column) := NA]
  observations <- data.table::rbindlist(
    list(history[, ..columns], current[, ..columns]),
    use.names = TRUE,
    fill = TRUE
  )
  observations <- unique(
    observations,
    by = c("feed_url", "checked_at", "validation_status")
  )
  data.table::setorder(observations, feed_url, checked_at)
  observations[, failure_streak := {
    streak <- 0L
    output <- integer(.N)
    for (index in seq_len(.N)) {
      streak <- if (isTRUE(usable[[index]])) 0L else streak + 1L
      output[[index]] <- streak
    }
    output
  }, by = feed_url]

  latest <- observations[, .SD[.N], by = feed_url]
  latest[, persistent_failure := !usable & failure_streak >= persistent_after]
  list(history = observations, latest = latest)
}

check_feed_rot <- function(resource, history = data.table::data.table(),
                           timeout = 12, cores = 1L,
                           persistent_after = 2L, rediscover = TRUE,
                           paths = "config/discovery_paths.csv") {
  resource <- data.table::copy(data.table::as.data.table(resource))
  required <- c("feed_url", "homepage")
  missing <- setdiff(required, names(resource))
  if (length(missing)) {
    stop("`resource` is missing columns: ", paste(missing, collapse = ", "),
         call. = FALSE)
  }
  if (anyDuplicated(resource$feed_url)) {
    stop("`resource$feed_url` must be unique.", call. = FALSE)
  }

  if (!nrow(history)) history <- seed_feed_rot_history(resource)
  validation <- validate_feeds(
    resource$feed_url,
    timeout = timeout,
    cores = cores
  )
  validation[, usable := feed_is_usable(validation)]
  classified <- classify_feed_rot(
    validation,
    history = history,
    persistent_after = persistent_after
  )

  metadata_columns <- setdiff(names(resource), names(classified$latest))
  latest <- cbind(
    resource[match(classified$latest$feed_url, feed_url), ..metadata_columns],
    classified$latest
  )
  persistent <- latest[persistent_failure == TRUE]
  replacements <- data.table::data.table()

  if (isTRUE(rediscover) && nrow(persistent)) {
    targets <- persistent[
      !is.na(homepage) & nzchar(homepage),
      .(feed_url, homepage)
    ]
    if (nrow(targets)) {
      discovery <- discover_feeds(
        targets$homepage,
        paths = paths,
        timeout = timeout,
        cores = cores
      )
      candidates <- validate_discovery(
        discovery,
        timeout = timeout,
        cores = cores
      )
      if (nrow(candidates)) {
        replacements <- candidates[feed_is_usable(candidates)]
        replacements <- replacements[
          targets,
          on = "homepage",
          nomatch = 0L,
          allow.cartesian = TRUE
        ]
        replacements <- replacements[feed_url != i.feed_url]
        data.table::setnames(replacements, "i.feed_url", "failed_feed_url")
      }
    }
  }

  list(
    latest = latest,
    history = classified$history,
    persistent_failures = persistent,
    replacement_candidates = replacements
  )
}
