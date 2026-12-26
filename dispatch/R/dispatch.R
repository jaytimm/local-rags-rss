# Data Center Dispatch pipeline.
#
#   items   <- dispatch_items(since)          # compact snapshots -> topic hits
#   items   <- dispatch_scrape(items)         # article text for the hits
#   triaged <- dispatch_triage(items)         # one small LLM call per article
#   body    <- dispatch_write(triaged, ...)   # one freeform writing call
#   ledger  <- dispatch_ledger(triaged, ...)  # thread updates, merged by code
#
# Citations: the model writes [id]; dispatch_cite() swaps in dated links.

dispatch_config <- list(
  pattern = "data cent(er|re)s?|hyperscale|server farm",
  triage_model = "gpt-5.4-mini",
  write_model = "gpt-6.2-sol",
  items_dir = "output/items",
  catalog = "output/local_rags_rss.csv",
  dispatch_dir = "dispatch",
  min_items = 10L,
  cores = 16L
)

# ---- OpenAI ---------------------------------------------------------------

dispatch_request <- function(model, system, user, json = FALSE) {
  body <- list(
    model = model,
    messages = list(
      list(role = "system", content = system),
      list(role = "user", content = user)
    )
  )
  if (json) body$response_format <- list(type = "json_object")
  httr2::request("https://api.openai.com/v1/chat/completions") |>
    httr2::req_auth_bearer_token(Sys.getenv("OPENAI_API_KEY")) |>
    httr2::req_body_json(body) |>
    httr2::req_timeout(600) |>
    httr2::req_retry(max_tries = 3)
}

dispatch_content <- function(resp) {
  httr2::resp_body_json(resp)$choices[[1]]$message$content
}

dispatch_prompt <- function(name) {
  paste(readLines(file.path(dispatch_config$dispatch_dir, "prompts",
                            paste0(name, ".md")), warn = FALSE),
        collapse = "\n")
}

# ---- Collect --------------------------------------------------------------

#' Topic hits from compact item snapshots, wire copy collapsed
dispatch_items <- function(since = as.Date("1900-01-01"), until = Sys.Date(),
                           seen = character()) {
  files <- Sys.glob(file.path(dispatch_config$items_dir, "*.csv.gz"))
  items <- data.table::rbindlist(lapply(files, function(f) {
    x <- data.table::fread(f, colClasses = "character")
    x[, snapshot := as.Date(sub("[.]csv[.]gz$", "", basename(f)))]
  }), fill = TRUE)
  items <- items[order(snapshot)][!duplicated(url)]

  catalog <- data.table::fread(dispatch_config$catalog, colClasses = "character")
  items <- catalog[, .(feed_url, outlet, state_abbr)][items, on = "feed_url"]

  pat <- dispatch_config$pattern
  items <- items[grepl(pat, title, ignore.case = TRUE) |
                   grepl(pat, description, ignore.case = TRUE)]
  items[, date := as.Date(substr(published_at, 1, 10))]
  items[is.na(date), date := snapshot]
  items <- items[date >= since & date <= until & !url %in% seen]

  # Collapse syndicated copies on normalized headline; keep earliest.
  items[, key := gsub("[^a-z0-9 ]", "", tolower(title))]
  items <- items[order(date)][, .(
    url = url[1], title = title[1], date = date[1], outlet = outlet[1],
    state = state_abbr[1], description = description[1],
    also = .N - 1L, all_urls = list(url)
  ), by = key]
  items[, id := seq_len(.N)]
  items[, key := NULL]
  items[]
}

#' Scrape hit articles; keep text in memory only
dispatch_scrape <- function(items) {
  s <- suppressWarnings(textpress::read_urls(items$url,
                                             cores = dispatch_config$cores))
  txt <- s$text[, .(text = paste(text, collapse = " ")), by = url]
  items <- txt[items, on = "url"]
  items[is.na(text), text := ""]
  items[]
}

# ---- Triage ---------------------------------------------------------------

#' Numbers in `summary` must appear in the source; else fall back to title
dispatch_check_numbers <- function(summary, source) {
  nums <- regmatches(summary, gregexpr("[0-9][0-9,.]*[0-9]|[0-9]", summary))[[1]]
  nums <- gsub(",", "", nums)
  src <- gsub(",", "", source)
  all(vapply(nums, function(n) grepl(n, src, fixed = TRUE), logical(1)))
}

dispatch_triage <- function(items) {
  system <- dispatch_prompt("triage")
  reqs <- lapply(seq_len(nrow(items)), function(k) {
    r <- items[k]
    user <- sprintf(
      "Outlet: %s (%s)\nDate: %s\nHeadline: %s\nDescription: %s\nText: %s",
      r$outlet, r$state, r$date, r$title, r$description,
      substr(r$text, 1, 4000)
    )
    dispatch_request(dispatch_config$triage_model, system, user, json = TRUE)
  })
  resps <- httr2::req_perform_parallel(reqs, on_error = "continue",
                                       max_active = 10)
  out <- data.table::rbindlist(lapply(seq_along(resps), function(k) {
    r <- resps[[k]]
    if (inherits(r, "error")) return(data.table::data.table(id = items$id[k]))
    j <- tryCatch(jsonlite::fromJSON(dispatch_content(r)),
                  error = function(e) list())
    data.table::data.table(
      id = items$id[k],
      relevance = j$relevance %||% NA_character_,
      place = j$place %||% "",
      action = j$action %||% "other",
      summary = j$summary %||% NA_character_
    )
  }), fill = TRUE)
  items <- out[items, on = "id"]

  # Guard: unsupported numbers -> use the headline instead.
  items[, numbers_ok := mapply(
    dispatch_check_numbers, summary,
    paste(title, description, text)
  )]
  items[is.na(summary) | !numbers_ok, summary := title]
  items[is.na(relevance), relevance := "passing"]
  items[]
}

`%||%` <- function(x, y) if (is.null(x) || !length(x)) y else x

dispatch_item_lines <- function(triaged) {
  t <- triaged[relevance == "core"]
  t[, sprintf("[%d] %s | %s (%s) | %s | %s | %s",
              id, date, outlet, state, place, action, summary)]
}

# ---- Write & cite ---------------------------------------------------------

dispatch_write <- function(triaged, mode = c("regular", "baseline"),
                           ledger = list(), prev_lede = "") {
  mode <- match.arg(mode)
  user <- paste0(
    "MODE: ", mode, "\n\n",
    "LEDGER:\n", jsonlite::toJSON(ledger, auto_unbox = TRUE), "\n\n",
    "PREVIOUS LEDE:\n", prev_lede, "\n\n",
    "ITEMS:\n", paste(dispatch_item_lines(triaged), collapse = "\n")
  )
  req <- dispatch_request(dispatch_config$write_model,
                          dispatch_prompt("write"), user)
  dispatch_content(httr2::req_perform(req))
}

#' Replace [id] / [id, id] markers with dated links; drop unknown ids
dispatch_cite <- function(body, triaged) {
  ref <- triaged[, .(id, url, outlet, date, also)]
  body <- gsub("\\]\\s*\\[", ", ", body)  # [6][9] -> [6, 9]
  fmt <- function(ids) {
    ids <- as.integer(trimws(strsplit(ids, ",")[[1]]))
    r <- ref[match(ids, id)][!is.na(id)]
    if (!nrow(r)) return("")
    links <- sprintf("[%s, %s](%s)", r$outlet,
                     format(r$date, "%b %-d"), r$url)
    paste0(" (", paste(links, collapse = "; "), ")")
  }
  m <- gregexpr("\\s?\\[[0-9]+(\\s*,\\s*[0-9]+)*\\]", body)
  hits <- regmatches(body, m)[[1]]
  repl <- vapply(hits, function(h) fmt(gsub("[^0-9,]", "", h)), character(1))
  regmatches(body, m) <- list(repl)
  body
}

# ---- Ledger ---------------------------------------------------------------

dispatch_ledger <- function(triaged, ledger = list()) {
  user <- paste0(
    "LEDGER:\n", jsonlite::toJSON(ledger, auto_unbox = TRUE), "\n\n",
    "ITEMS:\n", paste(dispatch_item_lines(triaged), collapse = "\n")
  )
  req <- dispatch_request(dispatch_config$write_model,
                          dispatch_prompt("ledger"), user, json = TRUE)
  upd <- jsonlite::fromJSON(dispatch_content(httr2::req_perform(req)),
                            simplifyVector = FALSE)$threads

  ref <- triaged[, .(id, url, outlet)]
  upd <- lapply(upd, function(t) {
    t$events <- lapply(t$events, function(e) {
      r <- ref[match(as.integer(unlist(e$item_ids)), id)][!is.na(id)]
      e$item_ids <- NULL
      e$sources <- lapply(seq_len(nrow(r)), function(k)
        list(outlet = r$outlet[k], url = r$url[k]))
      e
    })
    t
  })

  ids <- vapply(ledger, `[[`, "", "id")
  for (t in upd) {
    k <- match(t$id, ids)
    if (is.na(k)) {
      ledger[[length(ledger) + 1L]] <- list(
        id = t$id, title = t$title, place = t$place,
        events = t$events, watch = t$watch %||% ""
      )
      ids <- c(ids, t$id)
    } else {
      ledger[[k]]$events <- c(ledger[[k]]$events, t$events)
      if (nzchar(t$watch %||% "")) ledger[[k]]$watch <- t$watch
    }
  }
  ledger
}
