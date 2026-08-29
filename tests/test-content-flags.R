invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

text <- data.table::data.table(
  doc_id = c(1L, 1L, 2L, 2L, 3L, 3L, 4L),
  url = c("a", "a", "b", "b", "c", "c", "d"),
  text = c(
    "The pastor spoke at Sunday service about faith.",
    "Congregation members prayed together after church.",
    "The Associated Press contributed to this report.",
    "Local officials announced a new budget on Tuesday.",
    "Subscribe now to read the rest of this article.",
    "Sign in to continue reading, or become a member to continue reading.",
    "The county fair opens Friday with a parade downtown."
  )
)

flags <- add_content_flags(text)

stopifnot(
  nrow(flags) == 4L,
  identical(sort(names(flags)),
            sort(c("doc_id", "url", "flag_syndicated", "flag_faith", "flag_paywalled"))),

  isTRUE(flags[doc_id == 1L]$flag_faith),
  !isTRUE(flags[doc_id == 1L]$flag_syndicated),
  !isTRUE(flags[doc_id == 1L]$flag_paywalled),

  isTRUE(flags[doc_id == 2L]$flag_syndicated),
  !isTRUE(flags[doc_id == 2L]$flag_faith),

  isTRUE(flags[doc_id == 3L]$flag_paywalled),
  !isTRUE(flags[doc_id == 3L]$flag_faith),
  !isTRUE(flags[doc_id == 3L]$flag_syndicated),

  !isTRUE(flags[doc_id == 4L]$flag_faith),
  !isTRUE(flags[doc_id == 4L]$flag_syndicated),
  !isTRUE(flags[doc_id == 4L]$flag_paywalled)
)

empty <- add_content_flags(text[0])
stopifnot(nrow(empty) == 0L)

cat("content-flags tests passed\n")
