# Render dispatch issues and the issue index into blog/packages/dispatch/.
#
# Pages are knit from blog/packages/ (so the post template's assets resolve),
# then moved one level down and the template's header links re-pointed.

# Knit from the blog's packages/ folder (for its post template); write the
# page into this repo's site/ folder. The blog's weekly workflow copies it in.
blog_packages <- path.expand(Sys.getenv(
  "BLOG_PACKAGES", "~/Dropbox/GitHub/blog/packages"
))
dispatch_out <- Sys.getenv("DISPATCH_OUT", "site/data-center-dispatch")

dispatch_nav <- function(active = "dispatch") {
  sprintf(paste0(
    '<div class="pkg-nav">\n',
    '  <a href="../puremoe.html">puremoe</a>\n',
    '  <a href="../textpress.html">textpress</a>\n',
    '  <a href="../feed-health.html">feed health</a>\n',
    '  <a href="index.html"%s>dispatch: data centers</a>\n',
    '  <span class="pkg-meta">%%s</span>\n',
    '</div>\n'
  ), if (active == "dispatch") ' class="active"' else "")
}

dispatch_knit <- function(rmd_text, out_name, title, subtitle) {
  out_dir <- dispatch_out
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  tmp <- file.path(blog_packages, paste0("_", out_name, ".Rmd"))
  on.exit(unlink(tmp), add = TRUE)
  header <- c(
    "---",
    sprintf('title: "%s"', title),
    sprintf('date: "%s"', subtitle),
    "output:",
    "  html_document:",
    "    theme: null",
    "    mathjax: null",
    "    self_contained: true",
    "    template: ../assets/template-posts.html",
    "---", ""
  )
  writeLines(c(header, rmd_text), tmp)
  rmarkdown::render(tmp, quiet = TRUE, envir = new.env())
  html_tmp <- sub("[.]Rmd$", ".html", tmp)
  html <- readLines(html_tmp, warn = FALSE)
  unlink(html_tmp)
  for (p in c("index.html", "about.html", "packages/index.html", "feed.xml")) {
    html <- gsub(sprintf('href="../%s"', p), sprintf('href="../../%s"', p),
                 html, fixed = TRUE)
  }
  writeLines(html, file.path(out_dir, paste0(out_name, ".html")))
}

dispatch_render_issue <- function(issue_dir) {
  meta <- jsonlite::read_json(file.path(issue_dir, "meta.json"))
  body <- readLines(file.path(issue_dir, "issue.md"), warn = FALSE)
  date <- as.Date(meta$date)
  stamp <- sprintf(
    "No. %d &middot; %s stories from %s outlets &middot; Generated %s",
    meta$number, meta$n_core, meta$n_outlets, meta$generated
  )
  footer <- c(
    "", "---", "",
    paste0(
      "*Summaries are generated automatically by an LLM from local news ",
      "coverage collected through the textpress local RSS catalog. Follow ",
      "the links for the original reporting. Some papers are paywalled to ",
      "the scraper; those items are summarized from headlines and feed ",
      "descriptions.*"
    )
  )
  dispatch_knit(
    c(sprintf(dispatch_nav(), stamp), "", body, footer),
    out_name = format(date),
    title = "Data Center Dispatch",
    subtitle = paste(meta$label, "\u2014", format(date, "%B %-d, %Y"))
  )
}

dispatch_render_index <- function(issues_root) {
  dirs <- sort(list.dirs(issues_root, recursive = FALSE), decreasing = TRUE)
  rows <- vapply(dirs, function(d) {
    m <- jsonlite::read_json(file.path(d, "meta.json"))
    sprintf("### [No. %d \u2014 %s](%s.html)\n\n%s\n",
            m$number, format(as.Date(m$date), "%B %-d, %Y"), m$date,
            m$lede_short)
  }, character(1))
  latest <- if (length(dirs)) basename(dirs[1]) else "none"
  intro <- paste0(
    "A fortnightly, fully automated roundup of what US local newspapers ",
    "report about data centers: moratoriums, zoning fights, state rules, ",
    "tax breaks, and power and water. Built from the ",
    "[textpress](../textpress.html) local RSS catalog ",
    "([feed health](../feed-health.html)); stories are triaged and written ",
    "up by an LLM, with every claim linked to its source."
  )
  dispatch_knit(
    c(sprintf(dispatch_nav(), paste("Latest issue:", latest)), "",
      intro, "", rows),
    out_name = "index",
    title = "Data Center Dispatch",
    subtitle = "What local papers are saying about data centers, every two weeks"
  )
}

# ---- Single living page: latest issue + storylines ------------------------

# Fixed sections get a colored panel (palette from the blog style guide).
dispatch_style <- c(
  "<style>",
  ".dd-panel { padding: 0.9em 1.2em 0.4em; margin: 1.6em 0; border-radius: 4px; border-left: 4px solid; }",
  ".dd-panel h2 { margin-top: 0.2em; font-size: 1.15em; letter-spacing: 0.02em; }",
  ".dd-lede { background: #F4F0F8; border-color: #9467bd; padding-bottom: 0.9em; }",
  ".dd-lede p { margin: 0; }",
  ".dd-short { background: #FBF3EA; border-color: #D9783F; }",
  ".dd-short h2 { color: #B35E2C; }",
  ".dd-watch { background: #EEF4F1; border-color: #4F7A6B; }",
  ".dd-watch h2 { color: #3E6255; }",
  ".dd-story { background: #F7F3EE; border-color: #C2956E; }",
  ".dd-story h2 { color: #8A6542; }",
  ".dd-story li { margin-bottom: 0.5em; }",
  "</style>", ""
)

#' Wrap a `## heading` section (up to the next ##) in a fenced div
dispatch_panel <- function(body, heading, class) {
  start <- grep(paste0("^##\\s+", heading, "\\s*$"), body, ignore.case = TRUE)[1]
  if (is.na(start)) return(body)
  nxt <- grep("^##\\s", body)
  end <- c(nxt[nxt > start], length(body) + 1L)[1] - 1L
  c(body[seq_len(start - 1L)],
    paste0("::: {.dd-panel .", class, "}"), body[start:end], ":::", "",
    body[setdiff(seq_along(body), seq_len(end))])
}

dispatch_storylines <- function(ledger, as_of, days = 60L, n = 10L) {
  if (!length(ledger)) return(character())
  last_date <- function(t) max(as.Date(vapply(t$events, `[[`, "", "date")))
  keep <- Filter(function(t) length(t$events) >= 2L &&
                   last_date(t) >= as_of - days, ledger)
  if (!length(keep)) return(character())
  keep <- keep[order(-as.numeric(vapply(keep, last_date, as.Date(NA))))]
  keep <- head(keep, n)
  lines <- vapply(keep, function(t) {
    ev <- t$events[order(vapply(t$events, `[[`, "", "date"))]
    steps <- vapply(ev, function(e) {
      d <- format(as.Date(e$date), "%b %-d")
      if (length(e$sources)) d <- sprintf("[%s](%s)", d, e$sources[[1]]$url)
      sprintf("%s (%s)", e$event, d)
    }, "")
    sprintf("- **%s** &mdash; %s", t$title, paste(steps, collapse = " &rarr; "))
  }, "")
  c("## Storylines",
    "",
    sprintf(paste0("*Threads with more than one development, most recent ",
                   "first, active in the last %d days. Carried across ",
                   "issues.*"), days),
    "",
    lines)
}

dispatch_render_latest <- function(issues_root) {
  d <- tail(sort(list.dirs(issues_root, recursive = FALSE)), 1)
  meta <- jsonlite::read_json(file.path(d, "meta.json"))
  ledger <- jsonlite::read_json(file.path(d, "ledger.json"))
  body <- readLines(file.path(d, "issue.md"), warn = FALSE)
  date <- as.Date(meta$date)
  stamp <- sprintf(
    "No. %d &middot; %s stories from %s outlets &middot; %s",
    meta$number, meta$n_core, meta$n_outlets, meta$coverage
  )
  intro <- paste0(
    "*A fortnightly, fully automated roundup of what US local newspapers ",
    "report about data centers, built from the ",
    "[textpress](../textpress.html) local RSS catalog ",
    "([feed health](../feed-health.html)). Stories are triaged and written ",
    "up by an LLM; every claim links to its source. This page is replaced ",
    "each issue.*"
  )
  footer <- c(
    "", "---", "",
    sprintf(paste0(
      "*Generated %s with %s (triage) and %s (writing). Some papers are ",
      "paywalled to the scraper; those items are summarized from headlines ",
      "and feed descriptions.*"),
      meta$generated, meta$models$triage_model, meta$models$write_model)
  )
  # Label the lede so it reads as the issue's opening, not more intro.
  first <- which(nzchar(trimws(body)) & !grepl("^#", body))[1]
  lab <- if (identical(meta$mode, "baseline")) "State of play." else "This fortnight."
  body[first] <- paste0("**", lab, "** ", body[first])
  body <- c(body[seq_len(first - 1L)], "::: {.dd-panel .dd-lede}", body[first],
            ":::", body[-seq_len(first)])
  body <- dispatch_panel(body, "The short version", "dd-short")
  body <- dispatch_panel(body, "Watch", "dd-watch")
  story <- dispatch_storylines(ledger, date)
  if (length(story)) story <- c("::: {.dd-panel .dd-story}", story, ":::")
  dispatch_knit(
    c(dispatch_style, sprintf(dispatch_nav(), stamp), "", intro, "", body, "",
      story, footer),
    out_name = "index",
    title = "Data Center Dispatch",
    subtitle = paste(meta$label, "\u2014", format(date, "%B %-d, %Y"))
  )
}
