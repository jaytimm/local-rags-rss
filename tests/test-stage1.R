invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

fixture <- Sys.getenv("THREEDLNEWS_FILE", unset = "")
if (!nzchar(fixture) || !file.exists(fixture)) {
  message("SKIP: set THREEDLNEWS_FILE to a 3DLNews json.gz snapshot")
  quit(status = 0L)
}

stage1 <- check_stage1(ingest_3dlnews(fixture))
stopifnot(
  nrow(stage1$outlets) > 9000L,
  nrow(stage1$feeds) > 4000L,
  all(c("AK", "WY") %in% stage1$outlets$state_abbr),
  any(stage1$feeds$feed_url != stage1$feeds$feed_url_raw)
)

message("PASS: 3DLNews stage 1 ingestion")
