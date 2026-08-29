feed_datetime <- function(value) {
  value <- trimws(value)
  value <- value[nzchar(value)]
  if (!length(value)) return(as.POSIXct(NA, tz = "UTC"))

  parsed <- suppressWarnings(lubridate::parse_date_time(
    value,
    orders = c(
      "a, d b Y H:M:S z", "a, d b Y H:M z", "d b Y H:M:S z",
      "Ymd HMSz", "Ymd HMz", "Ymd HMS", "Ymd HM", "Ymd"
    ),
    tz = "UTC",
    quiet = TRUE
  ))
  parsed <- parsed[!is.na(parsed)]
  if (!length(parsed)) as.POSIXct(NA, tz = "UTC") else max(parsed)
}

feed_freshness <- function(latest_item_at, checked_at = Sys.time()) {
  if (is.na(latest_item_at)) return("unknown")
  age <- as.numeric(difftime(checked_at, latest_item_at, units = "days"))
  if (age <= 30) return("active")
  if (age <= 90) return("quiet")
  if (age <= 180) return("review")
  "stale"
}

feed_first_text <- function(node, names) {
  xpath <- paste0(".//*[local-name()='", names, "']", collapse = " | ")
  values <- trimws(xml2::xml_text(xml2::xml_find_all(node, xpath)))
  values <- values[nzchar(values)]
  if (length(values)) values[[1L]] else NA_character_
}

validate_feed <- function(feed_url, timeout = 12) {
  started <- Sys.time()
  checked_at <- as.POSIXct(started, tz = "UTC")
  result <- data.table::data.table(
    feed_url = feed_url,
    final_url = NA_character_,
    http_status = NA_integer_,
    content_type = NA_character_,
    feed_type = NA_character_,
    feed_title = NA_character_,
    item_count = NA_integer_,
    article_link_count = NA_integer_,
    latest_item_at = as.POSIXct(NA, tz = "UTC"),
    freshness = NA_character_,
    validation_status = NA_character_,
    error = NA_character_,
    checked_at = checked_at,
    elapsed_seconds = NA_real_
  )

  finish <- function(status, error_message = NA_character_) {
    result[, `:=`(
      validation_status = status,
      error = error_message,
      elapsed_seconds = as.numeric(difftime(Sys.time(), started, units = "secs"))
    )]
    result
  }

  if (!is.character(feed_url) || length(feed_url) != 1L ||
      is.na(feed_url) || !grepl("^https?://", feed_url, ignore.case = TRUE)) {
    return(finish("invalid_url", "Feed URL must be one public HTTP(S) URL."))
  }

  response <- tryCatch(
    httr::GET(
      feed_url,
      httr::timeout(timeout),
      httr::user_agent(paste(
        "local-rags-rss/0.1",
        "(+https://github.com/jaytimm/local-rags-rss)"
      ))
    ),
    error = identity
  )
  if (inherits(response, "error")) {
    return(finish("request_error", conditionMessage(response)))
  }

  response_content_type <- httr::headers(response)[["content-type"]]
  if (is.null(response_content_type)) response_content_type <- NA_character_
  result[, `:=`(
    final_url = response$url,
    http_status = httr::status_code(response),
    content_type = response_content_type
  )]
  if (result$http_status >= 400L) {
    return(finish("http_error", httr::http_status(response)$message))
  }

  document <- tryCatch(
    suppressWarnings(xml2::read_xml(httr::content(response, as = "raw"))),
    error = identity
  )
  if (inherits(document, "error")) {
    return(finish("parse_error", conditionMessage(document)))
  }

  root <- tolower(xml2::xml_name(xml2::xml_root(document)))
  detected_feed_type <- switch(
    root, rss = "rss", feed = "atom", rdf = "rdf", NA_character_
  )
  result[, feed_type := detected_feed_type]
  if (is.na(detected_feed_type)) {
    return(finish("not_feed", paste("XML root is", root)))
  }

  entries <- xml2::xml_find_all(
    document,
    "//*[local-name()='item' or local-name()='entry']"
  )
  result[, item_count := length(entries)]
  if (!length(entries)) {
    result[, freshness := "unknown"]
    return(finish("empty"))
  }

  title_node <- xml2::xml_find_first(
    document,
    "/*[local-name()='rss']/*[local-name()='channel']/*[local-name()='title'][1] | /*[local-name()='feed']/*[local-name()='title'][1] | /*[local-name()='RDF']/*[local-name()='channel']/*[local-name()='title'][1]"
  )
  title <- trimws(xml2::xml_text(title_node))
  if (length(title) && !is.na(title) && nzchar(title)) result[, feed_title := title]

  has_link <- vapply(entries, function(entry) {
    nodes <- xml2::xml_find_all(entry, "./*[local-name()='link']")
    if (!length(nodes)) return(FALSE)
    href <- xml2::xml_attr(nodes, "href")
    text <- trimws(xml2::xml_text(nodes))
    any(nzchar(c(href[!is.na(href)], text[!is.na(text)])))
  }, logical(1))
  result[, article_link_count := sum(has_link)]

  dates <- unlist(lapply(entries, function(entry) {
    nodes <- xml2::xml_find_all(
      entry,
      "./*[local-name()='pubDate' or local-name()='published' or local-name()='date' or local-name()='issued' or local-name()='created' or local-name()='updated' or local-name()='modified']"
    )
    xml2::xml_text(nodes)
  }), use.names = FALSE)
  latest <- feed_datetime(dates)
  result[, `:=`(
    latest_item_at = latest,
    freshness = feed_freshness(latest, checked_at)
  )]
  finish("valid")
}

validate_feeds <- function(feed_urls, timeout = 12, cores = 1L) {
  feed_urls <- unique(trimws(as.character(feed_urls)))
  feed_urls <- feed_urls[!is.na(feed_urls) & nzchar(feed_urls)]
  if (!length(feed_urls)) return(validate_feed(NA_character_)[0])

  worker <- function(url) {
    tryCatch(
      validate_feed(url, timeout = timeout),
      error = function(error) {
        data.table::data.table(
          feed_url = url, final_url = NA_character_, http_status = NA_integer_,
          content_type = NA_character_, feed_type = NA_character_,
          feed_title = NA_character_, item_count = NA_integer_,
          article_link_count = NA_integer_,
          latest_item_at = as.POSIXct(NA, tz = "UTC"),
          freshness = NA_character_, validation_status = "worker_error",
          error = conditionMessage(error),
          checked_at = as.POSIXct(Sys.time(), tz = "UTC"),
          elapsed_seconds = NA_real_
        )
      }
    )
  }
  cores <- max(1L, as.integer(cores))
  results <- if (.Platform$OS.type != "windows" && cores > 1L) {
    parallel::mclapply(feed_urls, worker, mc.cores = cores)
  } else {
    lapply(feed_urls, worker)
  }
  output <- data.table::rbindlist(results, use.names = TRUE, fill = TRUE)
  missing <- setdiff(feed_urls, output$feed_url)
  if (length(missing)) {
    missing_rows <- lapply(missing, function(url) {
      data.table::data.table(
        feed_url = url, final_url = NA_character_, http_status = NA_integer_,
        content_type = NA_character_, feed_type = NA_character_,
        feed_title = NA_character_, item_count = NA_integer_,
        article_link_count = NA_integer_,
        latest_item_at = as.POSIXct(NA, tz = "UTC"),
        freshness = NA_character_, validation_status = "worker_error",
        error = "Parallel worker returned no result.",
        checked_at = as.POSIXct(Sys.time(), tz = "UTC"),
        elapsed_seconds = NA_real_
      )
    })
    output <- data.table::rbindlist(c(list(output), missing_rows), fill = TRUE)
  }
  output
}

validate_feeds_batched <- function(feed_urls, cache_path, timeout = 12,
                                   cores = 1L, batch_size = 25L,
                                   max_age_days = Inf) {
  feed_urls <- unique(trimws(as.character(feed_urls)))
  feed_urls <- feed_urls[!is.na(feed_urls) & nzchar(feed_urls)]
  dir.create(dirname(cache_path), recursive = TRUE, showWarnings = FALSE)

  cached <- if (file.exists(cache_path)) {
    data.table::fread(cache_path)
  } else {
    data.table::data.table()
  }
  completed <- fresh_cache_keys(
    cached, "feed_url", max_age_days = max_age_days
  )
  pending <- setdiff(feed_urls, completed)
  batches <- split(pending, ceiling(seq_along(pending) / as.integer(batch_size)))
  progress_message(
    "Feed validation: %d requested; %d cached; %d pending in %d batches",
    length(feed_urls), sum(feed_urls %in% completed), length(pending), length(batches)
  )

  for (batch_number in seq_along(batches)) {
    batch <- batches[[batch_number]]
    progress_message(
      "Feed validation batch %d/%d starting (%d URLs)",
      batch_number, length(batches), length(batch)
    )
    result <- validate_feeds(batch, timeout = timeout, cores = cores)
    append <- file.exists(cache_path) && file.info(cache_path)$size > 0L
    data.table::fwrite(result, cache_path, append = append, col.names = !append)
    completed <- unique(c(completed, result$feed_url))
    status <- result[, .N, by = validation_status]
    status_text <- paste(sprintf("%s=%d", status$validation_status, status$N), collapse = ", ")
    progress_message(
      "Feed validation batch %d/%d saved; %d/%d complete (%s)",
      batch_number, length(batches), sum(feed_urls %in% completed),
      length(feed_urls), status_text
    )
  }

  cached <- data.table::fread(cache_path)
  cached <- cached[!duplicated(feed_url, fromLast = TRUE)]
  cached[match(feed_urls, feed_url)]
}

feed_is_usable <- function(validation) {
  validation$validation_status == "valid" &
    validation$freshness %in% c("active", "quiet", "unknown")
}
