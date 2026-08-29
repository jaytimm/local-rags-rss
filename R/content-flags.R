content_flag_terms <- function() {
  list(
    syndicated = c(
      "associated press", "\\(ap\\)", "ap news", "reuters", "afp",
      "contributed to this report", "originally published by",
      "originally appeared (on|in)", "states newsroom", "wire report",
      "wire service"
    ),
    faith = c(
      "jesus christ", "\\bjesus\\b", "\\bchrist\\b", "\\bgod\\b",
      "\\bbible\\b", "biblical", "\\bchurch(es)?\\b", "\\bpastor\\b",
      "\\breverend\\b", "\\brev\\.", "\\bpriest\\b", "congregation",
      "\\bworship\\b", "\\bpray(er|ed|ing)?\\b", "faith-based",
      "\\bchristian(ity)?\\b", "\\bgospel\\b", "\\bscripture\\b",
      "\\bsermon\\b", "\\bministry\\b", "\\bminister\\b", "\\bbaptist\\b",
      "\\bmethodist\\b", "\\bcatholic\\b", "\\bevangelical\\b",
      "\\bparish\\b", "\\bdiocese\\b"
    ),
    paywalled = c(
      "subscribe (now |today )?to (continue|read)",
      "this (article|content|story) is for subscribers",
      "already a subscriber", "sign in to continue reading",
      "create a free account to (continue|read)",
      "unlock this article", "continue reading with a subscription",
      "digital subscription required",
      "become a member to continue reading", "\\bpaywall\\b"
    )
  )
}

content_flag_pattern <- function(terms) {
  paste0("(", paste(terms, collapse = "|"), ")")
}

add_content_flags <- function(text) {
  text <- data.table::as.data.table(text)
  required <- c("doc_id", "url", "text")
  missing <- setdiff(required, names(text))
  if (length(missing)) {
    stop("`text` is missing columns: ", paste(missing, collapse = ", "),
         call. = FALSE)
  }

  collapsed <- text[, .(article_text = paste(text, collapse = " ")),
                     by = .(doc_id, url)]
  terms <- content_flag_terms()
  for (flag_name in names(terms)) {
    pattern <- content_flag_pattern(terms[[flag_name]])
    collapsed[[paste0("flag_", flag_name)]] <- grepl(
      pattern, collapsed$article_text, ignore.case = TRUE, perl = TRUE
    )
  }
  collapsed[, article_text := NULL]
  collapsed[]
}
