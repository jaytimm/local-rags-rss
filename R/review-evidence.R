clean_evidence_text <- function(value) {
  value <- gsub("[\r\n\t]+", " ", value)
  value <- gsub("[[:space:]]+", " ", value)
  trimws(value)
}

fetch_feed_evidence <- function(feed_url, timeout = 10, item_limit = 8L) {
  result <- data.table::data.table(
    canonical_feed_url = feed_url,
    feed_evidence_status = NA_character_,
    live_feed_title = NA_character_,
    recent_item_titles = NA_character_,
    feed_evidence_error = NA_character_,
    evidence_checked_at = as.POSIXct(Sys.time(), tz = "UTC")
  )
  response <- tryCatch(
    httr::GET(
      feed_url, httr::timeout(timeout),
      httr::user_agent("local-rags-rss/0.1 (+https://github.com/jaytimm/local-rags-rss)")
    ),
    error = identity
  )
  if (inherits(response, "error")) {
    result[, `:=`(
      feed_evidence_status = "request_error",
      feed_evidence_error = conditionMessage(response)
    )]
    return(result)
  }
  if (httr::status_code(response) >= 400L) {
    result[, `:=`(
      feed_evidence_status = "http_error",
      feed_evidence_error = paste("HTTP", httr::status_code(response))
    )]
    return(result)
  }
  document <- tryCatch(
    suppressWarnings(xml2::read_xml(httr::content(response, as = "raw"))),
    error = identity
  )
  if (inherits(document, "error")) {
    result[, `:=`(
      feed_evidence_status = "parse_error",
      feed_evidence_error = conditionMessage(document)
    )]
    return(result)
  }
  title_node <- xml2::xml_find_first(
    document,
    "/*[local-name()='rss']/*[local-name()='channel']/*[local-name()='title'][1] | /*[local-name()='feed']/*[local-name()='title'][1] | /*[local-name()='RDF']/*[local-name()='channel']/*[local-name()='title'][1]"
  )
  live_title <- clean_evidence_text(xml2::xml_text(title_node))
  entries <- xml2::xml_find_all(
    document, "//*[local-name()='item' or local-name()='entry']"
  )
  item_titles <- vapply(entries, function(entry) {
    node <- xml2::xml_find_first(entry, "./*[local-name()='title'][1]")
    clean_evidence_text(xml2::xml_text(node))
  }, character(1))
  item_titles <- unique(item_titles[nzchar(item_titles)])
  result[, `:=`(
    feed_evidence_status = "ok",
    live_feed_title = if (nzchar(live_title)) live_title else NA_character_,
    recent_item_titles = if (length(item_titles)) {
      paste(head(item_titles, as.integer(item_limit)), collapse = " || ")
    } else NA_character_
  )]
  result
}

fetch_homepage_evidence <- function(homepage, timeout = 10) {
  result <- data.table::data.table(
    evidence_homepage = homepage,
    homepage_evidence_status = NA_character_,
    live_homepage_title = NA_character_,
    homepage_description = NA_character_,
    homepage_canonical_url = NA_character_,
    homepage_evidence_error = NA_character_,
    evidence_checked_at = as.POSIXct(Sys.time(), tz = "UTC")
  )
  response <- tryCatch(
    httr::GET(
      homepage, httr::timeout(timeout),
      httr::user_agent("local-rags-rss/0.1 (+https://github.com/jaytimm/local-rags-rss)")
    ),
    error = identity
  )
  if (inherits(response, "error")) {
    result[, `:=`(
      homepage_evidence_status = "request_error",
      homepage_evidence_error = conditionMessage(response)
    )]
    return(result)
  }
  if (httr::status_code(response) >= 400L) {
    result[, `:=`(
      homepage_evidence_status = "http_error",
      homepage_evidence_error = paste("HTTP", httr::status_code(response))
    )]
    return(result)
  }
  document <- tryCatch(
    suppressWarnings(xml2::read_html(httr::content(response, as = "raw"))),
    error = identity
  )
  if (inherits(document, "error")) {
    result[, `:=`(
      homepage_evidence_status = "parse_error",
      homepage_evidence_error = conditionMessage(document)
    )]
    return(result)
  }
  first_attr <- function(xpath, attribute) {
    node <- xml2::xml_find_first(document, xpath)
    value <- xml2::xml_attr(node, attribute)
    if (is.na(value) || !nzchar(value)) NA_character_ else clean_evidence_text(value)
  }
  page_title <- clean_evidence_text(xml2::xml_text(
    xml2::xml_find_first(document, "//title[1]")
  ))
  description <- first_attr(
    "//meta[translate(@name,'ABCDEFGHIJKLMNOPQRSTUVWXYZ','abcdefghijklmnopqrstuvwxyz')='description'][1] | //meta[@property='og:description'][1]",
    "content"
  )
  canonical <- first_attr("//link[@rel='canonical'][1]", "href")
  if (!is.na(canonical)) canonical <- xml2::url_absolute(canonical, response$url)
  result[, `:=`(
    homepage_evidence_status = "ok",
    live_homepage_title = if (nzchar(page_title)) page_title else NA_character_,
    homepage_description = description,
    homepage_canonical_url = canonical
  )]
  result
}

run_evidence_workers <- function(values, worker, cores = 1L) {
  cores <- max(1L, as.integer(cores))
  results <- if (.Platform$OS.type != "windows" && cores > 1L) {
    parallel::mclapply(values, worker, mc.cores = cores)
  } else {
    lapply(values, worker)
  }
  data.table::rbindlist(results, use.names = TRUE, fill = TRUE)
}

collect_review_evidence <- function(review, cache_dir = "data-intermediate/review-cache",
                                    timeout = 10, cores = 4L,
                                    batch_size = 25L, max_age_days = Inf) {
  dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
  feed_path <- file.path(cache_dir, "feed_evidence.csv")
  homepage_path <- file.path(cache_dir, "homepage_evidence.csv")
  feed_urls <- unique(review$canonical_feed_url)
  homepages <- unique(review$effective_homepage)

  collect <- function(values, path, key, worker, label) {
    cached <- if (file.exists(path)) data.table::fread(path) else data.table::data.table()
    if (nrow(cached) && !"evidence_checked_at" %in% names(cached)) {
      cached[, evidence_checked_at := as.POSIXct(
        file.info(path)$mtime, tz = "UTC"
      )]
      data.table::fwrite(cached, path)
    }
    completed <- fresh_cache_keys(
      cached, key, checked_at = "evidence_checked_at",
      max_age_days = max_age_days
    )
    pending <- setdiff(values, completed)
    batches <- split(pending, ceiling(seq_along(pending) / as.integer(batch_size)))
    progress_message(
      "%s evidence: %d requested; %d cached; %d pending in %d batches",
      label, length(values), sum(values %in% completed), length(pending), length(batches)
    )
    for (i in seq_along(batches)) {
      result <- run_evidence_workers(batches[[i]], worker, cores = cores)
      append <- file.exists(path) && file.info(path)$size > 0L
      data.table::fwrite(result, path, append = append, col.names = !append)
      progress_message(
        "%s evidence batch %d/%d saved (%d rows)",
        label, i, length(batches), nrow(result)
      )
    }
    data.table::fread(path)[!duplicated(get(key), fromLast = TRUE)]
  }

  feeds <- collect(
    feed_urls, feed_path, "canonical_feed_url",
    function(url) fetch_feed_evidence(url, timeout = timeout), "Feed"
  )
  pages <- collect(
    homepages, homepage_path, "evidence_homepage",
    function(url) fetch_homepage_evidence(url, timeout = timeout), "Homepage"
  )
  evidence <- feeds[review, on = "canonical_feed_url"]
  evidence <- pages[evidence, on = c(evidence_homepage = "effective_homepage")]
  evidence[, review_key := paste(outlet_id, canonical_feed_url, sep = "::")]
  data.table::setcolorder(evidence, c("review_key", setdiff(names(evidence), "review_key")))
  evidence
}

prepare_review_workbench <- function(evidence) {
  workbench <- data.table::copy(evidence)
  workbench[, live_identity_check := mapply(
    feed_identity_check, outlet, live_feed_title, USE.NAMES = FALSE
  )]
  workbench[, homepage_identity_check := mapply(
    feed_identity_check, outlet, live_homepage_title, USE.NAMES = FALSE
  )]
  workbench[, live_title_changed := !is.na(live_feed_title) &
    !is.na(feed_title) & live_feed_title != feed_title]
  workbench[, review_recommendation := data.table::fcase(
    review_reason == "shared_canonical_feed", "resolved_shared_coverage",
    review_reason == "topical_feed", "retain_noncanonical",
    feed_evidence_status != "ok", "recheck_feed",
    review_reason == "redirect_identity_unconfirmed" &
      homepage_identity_check == "match", "likely_approve",
    review_reason == "redirect_identity_unconfirmed" &
      homepage_identity_check == "mismatch", "likely_reject",
    review_reason == "title_identity_mismatch" &
      live_identity_check == "match", "likely_approve",
    review_reason == "title_identity_mismatch" &
      homepage_identity_check == "match", "inspect_feed_brand",
    review_reason == "title_identity_mismatch" &
      live_identity_check == "mismatch" &
      homepage_identity_check == "mismatch", "likely_reject",
    default = "manual_review"
  )]
  workbench[, recommendation_basis := data.table::fcase(
    review_recommendation == "resolved_shared_coverage",
      "Feed is already selected once and this outlet remains recorded in coverage.",
    review_recommendation == "retain_noncanonical",
      "Technically usable feed appears topical rather than general-news.",
    review_recommendation == "recheck_feed",
      "Current feed evidence could not be fetched and parsed.",
    review_recommendation == "likely_approve",
      "Refreshed publisher metadata now matches the outlet identity.",
    review_recommendation == "inspect_feed_brand",
      "Homepage matches the outlet but the feed uses a different title or brand.",
    review_recommendation == "likely_reject",
      "Refreshed feed/homepage identity evidence conflicts with the outlet.",
    default = "Deterministic evidence is insufficient for a recommendation."
  )]
  priority <- c(
    likely_reject = 1L, inspect_feed_brand = 2L, likely_approve = 3L,
    recheck_feed = 4L, manual_review = 5L, retain_noncanonical = 6L,
    resolved_shared_coverage = 7L
  )
  workbench[, review_priority := unname(priority[review_recommendation])]
  data.table::setorder(
    workbench, review_priority, state_abbr, outlet, canonical_feed_url
  )
  workbench
}
