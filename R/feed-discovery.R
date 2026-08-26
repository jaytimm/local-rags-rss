url_origin <- function(url) {
  sub("^(https?://[^/]+).*$", "\\1", url, ignore.case = TRUE)
}

fingerprint_cms <- function(html) {
  html <- tolower(html)
  if (grepl("wp-content|wp-json", html)) return("wordpress")
  if (grepl("arc-fusion|/arc/", html)) return("arc")
  if (grepl("townnews|tncms", html)) return("townnews")
  if (grepl("blox", html)) return("blox")
  "unknown"
}

inspect_homepage <- function(homepage, timeout = 12) {
  checked_at <- as.POSIXct(Sys.time(), tz = "UTC")
  empty_candidates <- data.table::data.table(
    homepage = character(), candidate_url = character(),
    discovery_method = character(), discovery_detail = character(),
    priority = integer()
  )
  check <- data.table::data.table(
    homepage = homepage, final_homepage = NA_character_,
    http_status = NA_integer_, cms = NA_character_,
    homepage_status = NA_character_, error = NA_character_,
    checked_at = checked_at
  )

  if (is.na(homepage) || !grepl("^https?://", homepage, ignore.case = TRUE)) {
    check[, `:=`(homepage_status = "invalid_url", error = "Invalid homepage URL")]
    return(list(check = check, autodiscovery = empty_candidates))
  }

  response <- tryCatch(
    httr::GET(
      homepage,
      httr::timeout(timeout),
      httr::user_agent(paste(
        "local-rags-rss/0.1",
        "(+https://github.com/jaytimm/local-rags-rss)"
      ))
    ),
    error = identity
  )
  if (inherits(response, "error")) {
    check[, `:=`(homepage_status = "request_error", error = conditionMessage(response))]
    return(list(check = check, autodiscovery = empty_candidates))
  }

  status <- httr::status_code(response)
  check[, `:=`(final_homepage = response$url, http_status = status)]
  if (status >= 400L) {
    check[, `:=`(homepage_status = "http_error", error = httr::http_status(response)$message)]
    return(list(check = check, autodiscovery = empty_candidates))
  }

  payload <- httr::content(response, as = "raw")
  document <- tryCatch(xml2::read_html(payload), error = identity)
  if (inherits(document, "error")) {
    check[, `:=`(homepage_status = "parse_error", error = conditionMessage(document))]
    return(list(check = check, autodiscovery = empty_candidates))
  }

  html <- paste(as.character(document), collapse = "")
  cms <- fingerprint_cms(html)
  check[, `:=`(cms = cms, homepage_status = "ok")]
  links <- xml2::xml_find_all(document, "//*[local-name()='head']//*[local-name()='link']")
  rel <- tolower(xml2::xml_attr(links, "rel"))
  type <- tolower(xml2::xml_attr(links, "type"))
  keep <- !is.na(rel) & grepl("alternate", rel) & !is.na(type) &
    type %in% c("application/rss+xml", "application/atom+xml")
  links <- links[keep]
  if (!length(links)) return(list(check = check, autodiscovery = empty_candidates))

  href <- xml2::xml_attr(links, "href")
  href <- href[!is.na(href) & nzchar(trimws(href))]
  candidate_urls <- unique(xml2::url_absolute(href, response$url))
  candidate_urls <- candidate_urls[
    !is.na(candidate_urls) & nzchar(candidate_urls) &
      grepl("^https?://", candidate_urls, ignore.case = TRUE)
  ]
  if (!length(candidate_urls)) {
    return(list(check = check, autodiscovery = empty_candidates))
  }
  candidates <- data.table::data.table(
    homepage = homepage,
    candidate_url = candidate_urls,
    discovery_method = "autodiscovery",
    discovery_detail = "html_link_alternate",
    priority = 0L
  )
  list(check = check, autodiscovery = candidates)
}

discover_feeds <- function(homepages, paths = "config/discovery_paths.csv",
                           timeout = 12, cores = 1L) {
  homepages <- unique(trimws(as.character(homepages)))
  homepages <- homepages[!is.na(homepages) & nzchar(homepages)]
  if (!length(homepages)) return(list(homepages = data.table::data.table(), candidates = data.table::data.table()))

  worker <- function(url) {
    tryCatch(
      inspect_homepage(url, timeout = timeout),
      error = function(error) {
        list(
          check = data.table::data.table(
            homepage = url, final_homepage = NA_character_,
            http_status = NA_integer_, cms = NA_character_,
            homepage_status = "worker_error",
            error = conditionMessage(error),
            checked_at = as.POSIXct(Sys.time(), tz = "UTC")
          ),
          autodiscovery = data.table::data.table(
            homepage = character(), candidate_url = character(),
            discovery_method = character(), discovery_detail = character(),
            priority = integer()
          )
        )
      }
    )
  }
  cores <- max(1L, as.integer(cores))
  inspected <- if (.Platform$OS.type != "windows" && cores > 1L) {
    parallel::mclapply(homepages, worker, mc.cores = cores)
  } else {
    lapply(homepages, worker)
  }
  checks <- data.table::rbindlist(lapply(inspected, `[[`, "check"), fill = TRUE)
  auto <- data.table::rbindlist(lapply(inspected, `[[`, "autodiscovery"), fill = TRUE)

  rules <- data.table::fread(paths)
  rules <- rules[enabled == TRUE]
  generated <- lapply(seq_len(nrow(checks[homepage_status == "ok"])), function(i) {
    current <- checks[homepage_status == "ok"][i]
    applicable <- rules[mode == "common" | (mode == "cms" & platform == current$cms)]
    if (!nrow(applicable)) return(NULL)
    origin <- url_origin(current$final_homepage)
    data.table::data.table(
      homepage = current$homepage,
      candidate_url = xml2::url_absolute(applicable$path, paste0(origin, "/")),
      discovery_method = ifelse(applicable$mode == "cms", "cms_path", "common_path"),
      discovery_detail = applicable$path_id,
      priority = applicable$priority
    )
  })
  candidates <- data.table::rbindlist(c(list(auto), generated), fill = TRUE)
  if (nrow(candidates)) {
    candidates <- unique(candidates, by = c("homepage", "candidate_url"))
    data.table::setorder(candidates, priority, homepage, candidate_url)
  }
  list(homepages = checks, candidates = candidates)
}

validate_discovery <- function(discovery, timeout = 12, cores = 1L) {
  candidates <- data.table::copy(discovery$candidates)
  if (!nrow(candidates)) return(data.table::data.table())
  unresolved <- unique(candidates$homepage)
  results <- list()
  part <- 0L

  for (current_priority in sort(unique(candidates$priority))) {
    batch <- candidates[priority == current_priority & homepage %in% unresolved]
    if (!nrow(batch)) next
    validation <- validate_feeds(batch$candidate_url, timeout = timeout, cores = cores)
    validation_rows <- match(batch$candidate_url, validation$feed_url)
    validation_columns <- setdiff(names(validation), "feed_url")
    batch[, feed_url := candidate_url]
    batch <- cbind(
      batch,
      validation[validation_rows, ..validation_columns]
    )
    part <- part + 1L
    results[[part]] <- batch
    successful <- unique(batch[feed_is_usable(batch), homepage])
    unresolved <- setdiff(unresolved, successful)
    if (!length(unresolved)) break
  }
  data.table::rbindlist(results, use.names = TRUE, fill = TRUE)
}

discover_feeds_batched <- function(homepages, checks_path, candidates_path,
                                   paths = "config/discovery_paths.csv",
                                   timeout = 12, cores = 1L,
                                   batch_size = 25L, max_age_days = Inf) {
  homepages <- unique(trimws(as.character(homepages)))
  homepages <- homepages[!is.na(homepages) & nzchar(homepages)]
  dir.create(dirname(checks_path), recursive = TRUE, showWarnings = FALSE)

  old_checks <- if (file.exists(checks_path)) data.table::fread(checks_path) else data.table::data.table()
  completed <- fresh_cache_keys(
    old_checks, "homepage", max_age_days = max_age_days
  )
  pending <- setdiff(homepages, completed)
  old_candidates <- if (file.exists(candidates_path)) {
    data.table::fread(candidates_path)
  } else {
    data.table::data.table()
  }
  batches <- split(pending, ceiling(seq_along(pending) / as.integer(batch_size)))
  progress_message(
    "Homepage discovery: %d requested; %d cached; %d pending in %d batches",
    length(homepages), sum(homepages %in% completed), length(pending), length(batches)
  )

  for (batch_number in seq_along(batches)) {
    batch <- batches[[batch_number]]
    progress_message(
      "Homepage discovery batch %d/%d starting (%d homepages)",
      batch_number, length(batches), length(batch)
    )
    result <- discover_feeds(
      batch, paths = paths, timeout = timeout, cores = cores
    )
    append_checks <- file.exists(checks_path) && file.info(checks_path)$size > 0L
    data.table::fwrite(
      result$homepages, checks_path,
      append = append_checks, col.names = !append_checks
    )
    if (nrow(old_candidates)) {
      old_candidates <- old_candidates[!homepage %in% batch]
    }
    old_candidates <- data.table::rbindlist(
      list(old_candidates, result$candidates), use.names = TRUE, fill = TRUE
    )
    data.table::fwrite(old_candidates, candidates_path)
    completed <- unique(c(completed, result$homepages$homepage))
    status <- result$homepages[, .N, by = homepage_status]
    status_text <- paste(sprintf("%s=%d", status$homepage_status, status$N), collapse = ", ")
    progress_message(
      "Homepage discovery batch %d/%d saved; %d/%d complete (%s; %d candidates)",
      batch_number, length(batches), sum(homepages %in% completed),
      length(homepages), status_text, nrow(result$candidates)
    )
  }

  checks <- data.table::fread(checks_path)
  checks <- checks[!duplicated(homepage, fromLast = TRUE)]
  checks <- checks[match(homepages, homepage)]
  candidates <- if (file.exists(candidates_path)) {
    data.table::fread(candidates_path)[homepage %in% homepages]
  } else {
    data.table::data.table()
  }
  candidates <- candidates[
    !is.na(candidate_url) & nzchar(candidate_url) &
      grepl("^https?://", candidate_url, ignore.case = TRUE)
  ]
  candidates <- unique(candidates, by = c("homepage", "candidate_url"))
  list(homepages = checks, candidates = candidates)
}

validate_discovery_batched <- function(discovery, cache_path, timeout = 12,
                                       cores = 1L, batch_size = 25L,
                                       max_age_days = Inf) {
  candidates <- data.table::copy(discovery$candidates)
  if (!nrow(candidates)) return(data.table::data.table())
  unresolved <- unique(candidates$homepage)
  results <- list()
  part <- 0L

  for (current_priority in sort(unique(candidates$priority))) {
    batch <- candidates[priority == current_priority & homepage %in% unresolved]
    if (!nrow(batch)) next
    progress_message(
      "Discovery validation priority %s: %d candidates for %d unresolved homepages",
      current_priority, nrow(batch), data.table::uniqueN(batch$homepage)
    )
    validation <- validate_feeds_batched(
      batch$candidate_url, cache_path = cache_path, timeout = timeout,
      cores = cores, batch_size = batch_size, max_age_days = max_age_days
    )
    validation_rows <- match(batch$candidate_url, validation$feed_url)
    validation_columns <- setdiff(names(validation), "feed_url")
    batch[, feed_url := candidate_url]
    batch <- cbind(batch, validation[validation_rows, ..validation_columns])
    part <- part + 1L
    results[[part]] <- batch
    successful <- unique(batch[feed_is_usable(batch), homepage])
    unresolved <- setdiff(unresolved, successful)
    progress_message(
      "Discovery validation priority %s finished: %d homepages resolved; %d remain",
      current_priority, length(successful), length(unresolved)
    )
    if (!length(unresolved)) break
  }
  data.table::rbindlist(results, use.names = TRUE, fill = TRUE)
}
