# Render the blog's feed-health page from this repo's health outputs into
# site/feed-health.html; the blog's weekly workflow copies it in.
#
#   BLOG_PACKAGES=/path/to/blog/packages Rscript scripts/render-feed-health.R

root <- normalizePath(".")
blog_packages <- path.expand(Sys.getenv(
  "BLOG_PACKAGES", "~/Dropbox/GitHub/blog/packages"
))
params <- list(
  health_dir = file.path(root, "output/health"),
  catalog = file.path(root, "output/local_rags_rss.csv")
)
rmarkdown::render(
  file.path(blog_packages, "feed-health.Rmd"),
  output_dir = file.path(root, "site"),
  params = params,
  envir = new.env(),
  quiet = TRUE
)
