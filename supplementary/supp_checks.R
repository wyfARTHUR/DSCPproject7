#!/usr/bin/env Rscript
# Supplementary checks on a finished DSCP run. Reads the run's outputs only; changes nothing upstream.
# Usage: Rscript supp_checks.R <project_code_dir> <bundle_dir> <all_fits.parquet> <out_dir>
#   project_code_dir: the run's frozen code (code.tar.gz unpacked -> project/)
#   bundle_dir:       holds matching-bundle.rds and shard-NNNN-input.rds
# Questions answered:
#   1. Does the pipeline's print-vs-digital half-life ratio survive restricting to new releases
#      (print and digital first appear together, after the window start), popular titles, and
#      release cohorts?
#   2. Does a model-free half-life (months until share stays below half its peak) agree?
#   3. What do the average print and ebook trajectories look like over the months after release?
args <- commandArgs(TRUE)
if (length(args) != 4L) stop('Usage: supp_checks.R PROJECT BUNDLES ALL_FITS OUT')
proj <- normalizePath(args[1], mustWork = TRUE)
bundles <- normalizePath(args[2], mustWork = TRUE)
fits_path <- normalizePath(args[3], mustWork = TRUE)
out <- args[4]
owd <- setwd(proj)
source('R/common.R'); source('R/models.R'); source('chtc/bundle.R')
cfg <- jsonlite::fromJSON('config/analysis.json')
setwd(owd)
suppressPackageStartupMessages({ library(data.table); library(ggplot2) })
ncpu <- suppressWarnings(as.integer(Sys.getenv('DSCP_CPUS', '2'))); if (is.na(ncpu)) ncpu <- 2L
setDTthreads(ncpu); arrow::set_cpu_count(ncpu)
figs <- file.path(out, 'figures')
dir.create(figs, recursive = TRUE, showWarnings = FALSE)
t0 <- proc.time()[['elapsed']]
say <- function(...) message(sprintf('[%6.0fs] ', proc.time()[['elapsed']] - t0), ...)

start_m <- month_number(cfg$start_month); end_m <- month_number(cfg$end_month)
years <- seq.int(as.integer(substr(cfg$start_month, 1, 4)), as.integer(substr(cfg$end_month, 1, 4)))
NEW_BUFFER <- 6L     # print must first appear >= 6 months after the window start
SIMUL <- 3L          # digital first appearance within +-3 months of print = released together
FOLLOW <- 36L        # trajectory cohorts need 36 months of follow-up
POPULAR <- 10L       # popular: >= 10 checkouts in the peak month of both formats

unp <- 'unpacked'
unpack_bundle(file.path(bundles, 'matching-bundle.rds'), unp)
totals <- read_pq(file.path(unp, 'run/format_month_totals.parquet'))
works <- read_pq(file.path(unp, 'run/matching/eligible_works.parquet'))
say('eligible works: ', nrow(works))

# ---- per-shard pass: zero-fill exactly as 03_fit_shard.R, then series features + trajectories
series_features <- function(x) {
  setorder(x, work_id, format, month_index)
  x[, {
    pk <- which.max(share); ps <- share[pk]; pm <- month_index[pk]
    eh <- NA_real_; cens <- TRUE
    if (.N - pk >= 3L && ps > 0) {
      s <- share[(pk + 1L):.N]; mi <- month_index[(pk + 1L):.N]; L <- length(s)
      rm3 <- (s[1:(L - 2L)] + s[2:(L - 1L)] + s[3:L]) / 3   # 3 consecutive observed months
      hit <- which(rm3 <= ps / 2)[1]
      if (!is.na(hit)) { eh <- as.numeric(mi[hit] - pm); cens <- FALSE }
    }
    lastpos <- which(rev(checkouts) > 0)[1]   # trailing run of zero-checkout months
    list(first_month = month_index[1L], n_obs = .N, peak_month = pm, peak_share = ps,
         peak_checkouts = checkouts[pk], total_checkouts = sum(checkouts),
         followup_after_peak = month_index[.N] - pm, emp_half_life = eh, emp_censored = cens,
         trailing_zero = as.integer(if (is.na(lastpos)) .N else lastpos - 1L))
  }, by = .(work_id, format)]
}

work_flags <- function(f) {
  w <- dcast(f, work_id ~ format, value.var = c('first_month', 'peak_checkouts'))
  for (col in c('first_month_print', 'first_month_ebook', 'first_month_digital_audio',
                'peak_checkouts_print', 'peak_checkouts_ebook', 'peak_checkouts_digital_audio'))
    if (!col %in% names(w)) w[, (col) := NA_real_]
  w[, new_print := !is.na(first_month_print) & first_month_print >= start_m + NEW_BUFFER]
  w[, nr_ebook := new_print & !is.na(first_month_ebook) & abs(first_month_ebook - first_month_print) <= SIMUL]
  w[, nr_audio := new_print & !is.na(first_month_digital_audio) & abs(first_month_digital_audio - first_month_print) <= SIMUL]
  w[, release := pmin(first_month_print, first_month_ebook, first_month_digital_audio, na.rm = TRUE)]
  w[]
}

max_shards <- suppressWarnings(as.integer(Sys.getenv('SUPP_MAX_SHARDS', cfg$n_shards)))  # small smoke tests only
feat <- traj <- vector('list', min(cfg$n_shards, max_shards))
for (s in seq_len(min(cfg$n_shards, max_shards))) {
  unpack_bundle(file.path(bundles, sprintf('shard-%04d-input.rds', s)), unp)
  x <- rbindlist(lapply(years, function(y) read_pq(file.path(unp, 'run/shards', sprintf('%04d', s), paste0(y, '.parquet')))))
  x <- x[format_total > 0]
  x <- complete_zero_months(x, totals)
  x[, share := checkouts / format_total]
  f <- series_features(x)
  w <- work_flags(f)
  keep <- w[(nr_ebook | nr_audio) & release <= end_m - FOLLOW, .(work_id, release)]
  y <- merge(x[work_id %in% keep$work_id], keep, by = 'work_id')
  y <- merge(y, f[, .(work_id, format, peak_month, peak_share, followup_after_peak)], by = c('work_id', 'format'))
  y[, `:=`(m_rel = month_index - release, k_peak = month_index - peak_month, nshare = share / peak_share)]
  traj[[s]] <- y[(m_rel >= 0L & m_rel <= 60L) | (k_peak >= 0L & k_peak <= 48L),
                 .(work_id, format, period, m_rel, k_peak, followup_after_peak, nshare, share)]
  feat[[s]] <- f
  unlink(file.path(unp, 'run/shards', sprintf('%04d', s)), recursive = TRUE)
  if (s %% 8L == 0L) say('shard ', s, ' done')
}
feat <- rbindlist(feat); traj <- rbindlist(traj)
flags <- work_flags(feat)
say('series: ', nrow(feat), '; works: ', nrow(flags), '; trajectory rows: ', nrow(traj))

fits <- read_pq(fits_path)
fits <- merge(fits, feat[, .(work_id, format, first_month, peak_checkouts, emp_half_life, emp_censored, followup_after_peak)],
              by = c('work_id', 'format'), all.x = TRUE)
fits <- merge(fits, flags[, .(work_id, new_print, nr_ebook, nr_audio, release,
                              pk_p = peak_checkouts_print, pk_e = peak_checkouts_ebook, pk_a = peak_checkouts_digital_audio)],
              by = 'work_id', all.x = TRUE)

# ---- 1. fixed-effect comparison on subsets (same estimator as the pipeline)
subset_rows <- function(x, digital_ok) {
  # keep print rows of works with an eligible digital row, and the eligible digital rows
  x <- x[format == 'print' | digital_ok]
  ok <- x[, .(ok = 'print' %in% format && any(format != 'print')), by = work_id][ok == TRUE, work_id]
  x[work_id %in% ok]
}
start_ok <- function(x) x[, cens := any(first_month < start_m + NEW_BUFFER), by = work_id][cens == FALSE][, cens := NULL][]
subsets <- list(
  all_pipeline = function(x) x,
  drop_window_start = function(x) start_ok(copy(x)),
  new_release = function(x) subset_rows(x, (x$format == 'ebook' & x$nr_ebook) | (x$format == 'digital_audio' & x$nr_audio)),
  new_release_popular = function(x) {
    y <- subset_rows(x, (x$format == 'ebook' & x$nr_ebook & x$pk_e >= POPULAR) |
                        (x$format == 'digital_audio' & x$nr_audio & x$pk_a >= POPULAR))
    y[pk_p >= POPULAR]
  })
cohorts <- data.table(cohort = c('2010-07..2013-12', '2014-01..2016-12', '2017-01..2019-12', '2020-01..2022-12'),
                      lo = month_number(c('2010-07', '2014-01', '2017-01', '2020-01')),
                      hi = month_number(c('2013-12', '2016-12', '2019-12', '2022-12')))
fe_rows <- list()
for (nm in names(subsets)) for (sc in c('main', 'omit_pandemic')) {
  v <- compare_formats(subsets[[nm]](fits[scenario == sc]))
  fe_rows[[length(fe_rows) + 1L]] <- v[, `:=`(subset = nm, scenario = sc)]
}
for (sc in c('main', 'omit_pandemic')) for (i in seq_len(nrow(cohorts))) {
  x <- subsets$new_release(fits[scenario == sc])
  x <- x[release >= cohorts$lo[i] & release <= cohorts$hi[i]]
  v <- compare_formats(x)
  fe_rows[[length(fe_rows) + 1L]] <- v[, `:=`(subset = paste0('new_release_cohort_', cohorts$cohort[i]), scenario = sc)]
}
fe <- rbindlist(fe_rows, use.names = TRUE)
setcolorder(fe, c('subset', 'scenario', 'format'))
write_tsv(fe, file.path(out, 'supp_fe_comparison.tsv'))
say('FE subsets done')

# ---- 2. paired within-book summaries (fitted and model-free half-lives)
paired <- function(x, digital) {
  p <- x[format == 'print']; d <- x[format == digital]
  m <- merge(p, d, by = 'work_id', suffixes = c('_p', '_d'))
  m
}
pair_rows <- list(); emp_rows <- list()
for (nm in c('all_pipeline', 'new_release', 'new_release_popular')) for (dg in c('ebook', 'digital_audio')) {
  x <- subsets[[nm]](fits[scenario == 'main'])
  m <- paired(x[status == 'decaying' & is.finite(half_life) & half_life > 0], dg)
  if (nrow(m)) {
    lr <- log(m$half_life_d / m$half_life_p)
    wt <- tryCatch(suppressWarnings(wilcox.test(lr)$p.value), error = function(e) NA_real_)
    pair_rows[[length(pair_rows) + 1L]] <- data.table(subset = nm, digital = dg, pairs = nrow(m),
      median_hl_print = median(m$half_life_p), median_hl_digital = median(m$half_life_d),
      median_ratio = exp(median(lr)), geo_mean_ratio = exp(mean(lr)),
      share_digital_longer = mean(lr > 0), wilcoxon_p = wt)
  }
  # model-free: months until the 3-month mean share stays <= half the peak (censored if never)
  m <- paired(x, dg)
  if (nrow(m)) {
    m[, outcome := fifelse(!emp_censored_p & !emp_censored_d,
                           fifelse(emp_half_life_d > emp_half_life_p, 'digital_longer',
                                   fifelse(emp_half_life_d < emp_half_life_p, 'print_longer', 'tie')),
                   fifelse(emp_censored_d & !emp_censored_p & followup_after_peak_d > emp_half_life_p, 'digital_longer',
                   fifelse(emp_censored_p & !emp_censored_d & followup_after_peak_p > emp_half_life_d, 'print_longer', 'indeterminate')))]
    tab <- m[, .N, by = outcome]
    nd <- sum(tab[outcome == 'digital_longer', N]); np <- sum(tab[outcome == 'print_longer', N])
    both <- m[!emp_censored_p & !emp_censored_d]
    emp_rows[[length(emp_rows) + 1L]] <- data.table(subset = nm, digital = dg, works = nrow(m),
      digital_longer = nd, print_longer = np, ties = sum(tab[outcome == 'tie', N]),
      indeterminate = sum(tab[outcome == 'indeterminate', N]),
      share_digital_longer = if (nd + np) nd / (nd + np) else NA_real_,
      sign_test_p = if (nd + np) binom.test(nd, nd + np)$p.value else NA_real_,
      both_observed = nrow(both),
      median_emp_hl_print = if (nrow(both)) median(both$emp_half_life_p) else NA_real_,
      median_emp_hl_digital = if (nrow(both)) median(both$emp_half_life_d) else NA_real_,
      censored_print = mean(m$emp_censored_p), censored_digital = mean(m$emp_censored_d))
  }
}
pairs_tab <- rbindlist(pair_rows); emp_tab <- rbindlist(emp_rows)
write_tsv(pairs_tab, file.path(out, 'supp_paired_fitted_halflife.tsv'))
write_tsv(emp_tab, file.path(out, 'supp_paired_empirical_halflife.tsv'))

# fit quality among decaying fits, by subset
qual <- rbindlist(lapply(c('all_pipeline', 'new_release'), function(nm) {
  x <- subsets[[nm]](fits[scenario == 'main'])
  x[status == 'decaying', .(subset = nm, fits = .N, median_r2 = median(r_squared, na.rm = TRUE),
     q25_r2 = quantile(r_squared, 0.25, na.rm = TRUE), median_half_life = median(half_life)), by = format]
}))
status_new <- subsets$new_release(fits[scenario == 'main'])[, .N, by = .(format, status)][order(format, -N)]
write_tsv(qual, file.path(out, 'supp_fit_quality.tsv'))
write_tsv(status_new, file.path(out, 'supp_status_new_release.tsv'))

# sample flow
flow <- data.table(step = c('eligible works (print + >=1 digital)', 'works with print and ebook', 'works with print and digital audio',
                            'new release: print and ebook first appear within 3 months, after 2010-06',
                            'new release: print and audio first appear within 3 months, after 2010-06',
                            'new release ebook, decaying print and ebook fits (main)',
                            'new release audio, decaying print and audio fits (main)'),
  works = c(nrow(flags), flags[!is.na(first_month_print) & !is.na(first_month_ebook), .N],
            flags[!is.na(first_month_print) & !is.na(first_month_digital_audio), .N],
            flags[nr_ebook == TRUE, .N], flags[nr_audio == TRUE, .N],
            nrow(paired(subsets$new_release(fits[scenario == 'main'])[status == 'decaying'], 'ebook')),
            nrow(paired(subsets$new_release(fits[scenario == 'main'])[status == 'decaying'], 'digital_audio'))))
write_tsv(flow, file.path(out, 'supp_sample_flow.tsv'))
nrp <- paired(subsets$new_release(fits[scenario == 'main']), 'ebook')
nrp <- merge(works[, .(work_id, display_title, display_creator, total_checkouts)],
             nrp[, .(work_id, release = month_label(release_p), status_print = status_p, status_ebook = status_d,
                     half_life_print = half_life_p, half_life_ebook = half_life_d, r2_print = r_squared_p, r2_ebook = r_squared_d,
                     peak_print = peak_month_p, peak_ebook = peak_month_d, peak_checkouts_print = peak_checkouts_p,
                     peak_checkouts_ebook = peak_checkouts_d, emp_hl_print = emp_half_life_p, emp_hl_ebook = emp_half_life_d)],
             by = 'work_id')
write_tsv(nrp[order(-total_checkouts)], file.path(out, 'supp_new_release_print_ebook_pairs.tsv'))

# series that stop (>= 24 trailing zero months) while another format of the same book is still active:
# for a bestseller this looks like a catalog-record change or an expired license, not lost demand
feat[, other_active := { a <- trailing_zero < 12L; (sum(a) - a) > 0L }, by = work_id]
feat[, dropout := trailing_zero >= 24L & other_active]
dx <- merge(feat[, .(work_id, format, dropout, first_month)],
            flags[, .(work_id, nr_ebook, nr_audio, pk_p = peak_checkouts_print, pk_e = peak_checkouts_ebook,
                      pk_a = peak_checkouts_digital_audio)], by = 'work_id')
dx <- dx[first_month <= end_m - 36L]   # enough time for a 24-month run to be possible
drop_tab <- rbindlist(list(
  dx[nr_ebook == TRUE & format %in% c('print', 'ebook'), .(subset = 'new_release (print-ebook works)', series = .N, dropout_share = mean(dropout)), by = format],
  dx[nr_ebook == TRUE & pk_p >= POPULAR & pk_e >= POPULAR & format %in% c('print', 'ebook'),
     .(subset = 'new_release_popular (print-ebook works)', series = .N, dropout_share = mean(dropout)), by = format],
  dx[nr_audio == TRUE & pk_p >= POPULAR & pk_a >= POPULAR & format %in% c('print', 'digital_audio'),
     .(subset = 'new_release_popular (print-audio works)', series = .N, dropout_share = mean(dropout)), by = format]))
write_tsv(drop_tab, file.path(out, 'supp_dropout.tsv'))
say('paired summaries done')

# ---- 3. average trajectories for new releases with >= 36 months of follow-up
traj <- merge(traj, flags[, .(work_id, nr_ebook, nr_audio, release, pk_p = peak_checkouts_print,
                              pk_e = peak_checkouts_ebook, pk_a = peak_checkouts_digital_audio)], by = 'work_id')
avg_curve <- function(x, index, maxm) {
  x[get(index) >= 0L & get(index) <= maxm & is.finite(nshare),
    .(mean = mean(nshare), se = sd(nshare) / sqrt(.N), median = median(nshare), n = .N),
    by = c('format', index)][order(format, get(index))]
}
rel_e <- traj[nr_ebook == TRUE & format %in% c('print', 'ebook')]
rel_a <- traj[nr_audio == TRUE & format %in% c('print', 'digital_audio')]
pre <- function(x) x[release <= month_number('2016-12')]   # first 36 months end before 2020-03
cur <- rbindlist(list(
  avg_curve(rel_e, 'm_rel', FOLLOW)[, `:=`(pair = 'print vs ebook', cohort = 'all new releases (2010-07..2022-02)')],
  avg_curve(pre(rel_e), 'm_rel', FOLLOW)[, `:=`(pair = 'print vs ebook', cohort = 'pre-pandemic (released 2010-07..2016-12)')],
  avg_curve(rel_a, 'm_rel', FOLLOW)[, `:=`(pair = 'print vs digital audio', cohort = 'all new releases (2010-07..2022-02)')],
  avg_curve(pre(rel_a), 'm_rel', FOLLOW)[, `:=`(pair = 'print vs digital audio', cohort = 'pre-pandemic (released 2010-07..2016-12)')]))
setnames(cur, 'm_rel', 'months_since_release')
pk <- function(x) x[followup_after_peak >= FOLLOW]
cpk <- rbindlist(list(
  avg_curve(pk(rel_e), 'k_peak', FOLLOW)[, pair := 'print vs ebook'],
  avg_curve(pk(rel_a), 'k_peak', FOLLOW)[, pair := 'print vs digital audio']))
setnames(cpk, 'k_peak', 'months_since_peak')
write_tsv(cur, file.path(out, 'supp_traj_since_release.tsv'))
write_tsv(cpk, file.path(out, 'supp_traj_since_peak.tsv'))
traj_n <- rbindlist(list(
  rel_e[m_rel == 0L, .(pair = 'print vs ebook', cohort = 'all', works = uniqueN(work_id))],
  pre(rel_e)[m_rel == 0L, .(pair = 'print vs ebook', cohort = 'pre-pandemic', works = uniqueN(work_id))],
  rel_a[m_rel == 0L, .(pair = 'print vs digital audio', cohort = 'all', works = uniqueN(work_id))],
  pre(rel_a)[m_rel == 0L, .(pair = 'print vs digital audio', cohort = 'pre-pandemic', works = uniqueN(work_id))]))
pop_e <- rel_e[pk_p >= POPULAR & pk_e >= POPULAR]; pop_a <- rel_a[pk_p >= POPULAR & pk_a >= POPULAR]
cpop <- rbindlist(list(
  avg_curve(pop_e, 'm_rel', FOLLOW)[, `:=`(pair = 'print vs ebook', cohort = 'popular new releases (2010-07..2022-02)')],
  avg_curve(pre(pop_e), 'm_rel', FOLLOW)[, `:=`(pair = 'print vs ebook', cohort = 'popular, pre-pandemic (released 2010-07..2016-12)')],
  avg_curve(pop_a, 'm_rel', FOLLOW)[, `:=`(pair = 'print vs digital audio', cohort = 'popular new releases (2010-07..2022-02)')],
  avg_curve(pre(pop_a), 'm_rel', FOLLOW)[, `:=`(pair = 'print vs digital audio', cohort = 'popular, pre-pandemic (released 2010-07..2016-12)')]))
setnames(cpop, 'm_rel', 'months_since_release')
write_tsv(cpop, file.path(out, 'supp_traj_popular_since_release.tsv'))
traj_n <- rbindlist(list(traj_n,
  pop_e[m_rel == 0L, .(pair = 'print vs ebook', cohort = 'popular', works = uniqueN(work_id))],
  pre(pop_e)[m_rel == 0L, .(pair = 'print vs ebook', cohort = 'popular pre-pandemic', works = uniqueN(work_id))],
  pop_a[m_rel == 0L, .(pair = 'print vs digital audio', cohort = 'popular', works = uniqueN(work_id))],
  pre(pop_a)[m_rel == 0L, .(pair = 'print vs digital audio', cohort = 'popular pre-pandemic', works = uniqueN(work_id))]))
write_tsv(traj_n, file.path(out, 'supp_traj_counts.tsv'))

# Kaplan-Meier: months after peak until the 3-month mean share stays <= half the peak
km <- function(time, event) {
  tt <- sort(unique(time[event]))
  S <- cumprod(vapply(tt, function(t) 1 - sum(time == t & event) / sum(time >= t), numeric(1)))
  data.table(t = c(0, tt), surv = c(1, S))
}
kmx <- fits[scenario == 'main' & ((format == 'ebook' & nr_ebook) | format == 'print' & nr_ebook) & is.finite(followup_after_peak)]
kmx <- kmx[, .(time = fifelse(emp_censored, followup_after_peak, emp_half_life), event = !emp_censored), by = .(work_id, format)]
kmx <- kmx[time >= 0]
km_curves <- kmx[, km(time, event), by = format]
write_tsv(km_curves, file.path(out, 'supp_km_half_drop.tsv'))
say('trajectories done')

# ---- context: digital share of book checkouts by year (full-format denominators)
yt <- totals[, .(checkouts = sum(format_total), months = uniqueN(period)), by = .(year = as.integer(substr(period, 1, 4)), format)]
yw <- dcast(yt, year ~ format, value.var = 'checkouts')
yw[, digital_share := (ebook + digital_audio) / (ebook + digital_audio + print)]
yw[, ebook_share := ebook / (ebook + digital_audio + print)]
write_tsv(yw, file.path(out, 'supp_digital_share_by_year.tsv'))

# ---- figures
theme <- theme_minimal(base_size = 11) + theme(panel.grid.minor = element_blank(), plot.caption = element_text(hjust = 0))
cap <- 'Automatic title/creator matching; descriptive comparison'
save_plot <- function(p, name, w = 10, h = 5) {
  ggsave(file.path(figs, paste0(name, '.png')), p, width = w, height = h, dpi = 160)
  ggsave(file.path(figs, paste0(name, '.pdf')), p, width = w, height = h)
}
p <- ggplot(cur, aes(months_since_release, mean, color = format, fill = format)) +
  geom_ribbon(aes(ymin = mean - 1.96 * se, ymax = mean + 1.96 * se), alpha = 0.2, color = NA) +
  geom_line(linewidth = 0.8) + facet_grid(cohort ~ pair) +
  labs(x = 'Months since release (first appearance)', y = 'Mean share relative to own peak',
       title = 'New releases: average share trajectory by format (each series scaled by its own peak)',
       caption = paste0(cap, '. New release = print and digital first appear within 3 months, after 2010-06; 36 months of follow-up.')) + theme
save_plot(p, 'supp_trajectory_since_release', 11, 7)
p <- ggplot(cpk, aes(months_since_peak, mean, color = format, fill = format)) +
  geom_ribbon(aes(ymin = mean - 1.96 * se, ymax = mean + 1.96 * se), alpha = 0.2, color = NA) +
  geom_line(linewidth = 0.8) + facet_wrap(~pair) +
  labs(x = 'Months since the series peak', y = 'Mean share relative to peak',
       title = 'New releases: average post-peak decline by format', caption = paste0(cap, '. Series with >= 36 months after the peak.')) + theme
save_plot(p, 'supp_trajectory_since_peak', 10, 4.5)
p <- ggplot(cpop, aes(months_since_release, mean, color = format, fill = format)) +
  geom_ribbon(aes(ymin = mean - 1.96 * se, ymax = mean + 1.96 * se), alpha = 0.2, color = NA) +
  geom_line(linewidth = 0.8) + facet_grid(cohort ~ pair) +
  labs(x = 'Months since release (first appearance)', y = 'Mean share relative to own peak',
       title = 'Popular new releases: average share trajectory by format',
       caption = paste0(cap, '. Popular = >= 10 checkouts in the peak month of both formats; 36 months of follow-up.')) + theme
save_plot(p, 'supp_trajectory_popular', 11, 7)
p <- ggplot(km_curves, aes(t, surv, color = format)) + geom_step(linewidth = 0.8) +
  geom_hline(yintercept = 0.5, linetype = 2, color = 'grey50') +
  labs(x = 'Months after peak', y = 'Fraction still above half of peak',
       title = 'New releases (print vs ebook): time until share stays below half its peak (Kaplan-Meier)',
       caption = paste0(cap, '. Half-drop = first month whose 3-month mean share <= 0.5 x peak; censored at the window end.')) + theme
save_plot(p, 'supp_km_half_drop', 9, 4.5)
fe_plot <- fe[is.finite(ratio_to_print)]
fe_plot[, label := paste0(subset, ' | ', scenario)]
fe_plot[, label := factor(label, levels = rev(unique(label)))]
p <- ggplot(fe_plot, aes(ratio_to_print, label)) + geom_vline(xintercept = 1, linetype = 2, color = 'grey50') +
  geom_segment(aes(x = ci_low, xend = ci_high, yend = label), na.rm = TRUE) + geom_point(size = 2) +
  facet_wrap(~format) + scale_x_log10() +
  labs(x = 'Half-life ratio to print (book fixed effects, 95% CI)', y = NULL,
       title = 'Robustness of the digital-to-print half-life ratio', caption = cap) + theme
save_plot(p, 'supp_ratio_robustness', 11, 6)
pl <- rbindlist(lapply(c('ebook', 'digital_audio'), function(dg) {
  m <- paired(subsets$new_release(fits[scenario == 'main'])[status == 'decaying' & half_life > 0], dg)
  if (nrow(m)) m[, .(digital = dg, log2_ratio = log2(half_life_d / half_life_p))] else NULL
}))
if (nrow(pl)) {
  p <- ggplot(pl, aes(log2_ratio)) + geom_histogram(bins = 60, fill = 'grey40') +
    geom_vline(xintercept = 0, linetype = 2, color = 'red') + facet_wrap(~digital, scales = 'free_y') +
    coord_cartesian(xlim = c(-5, 5)) +
    labs(x = 'log2(digital half-life / print half-life), same book', y = 'Books',
         title = 'New releases: within-book half-life ratios (> 0 means the digital edition fades more slowly)', caption = cap) + theme
  save_plot(p, 'supp_paired_ratio_hist', 10, 4.5)
}
ywl <- melt(yw[, .(year, print, ebook, digital_audio)], id.vars = 'year', variable.name = 'format', value.name = 'checkouts')
p <- ggplot(yw, aes(year, digital_share)) + geom_line() + geom_point() +
  scale_y_continuous(labels = function(v) paste0(round(100 * v), '%'), limits = c(0, 1)) +
  labs(x = NULL, y = 'Digital share of book checkouts', title = 'Ebook + digital audio share of SPL book checkouts',
       caption = 'Full-format denominators; 2024 lacks May-June and 2025 covers Jan-Feb only') + theme
save_plot(p, 'supp_digital_share_by_year', 8, 4)

# ---- named bestseller examples (proposal mentions Lessons in Chemistry)
queries <- data.table(q = c('lessons in chemistry', 'where the crawdads sing', 'educated', 'a gentleman in moscow',
                            'the nightingale', 'little fires everywhere'),
                      who = c('garmus', 'owens', 'westover', 'towles', 'hannah', 'ng'))
ex <- rbindlist(lapply(seq_len(nrow(queries)), function(i) {
  hit <- works[startsWith(display_title, queries$q[i]) & grepl(queries$who[i], display_creator, fixed = TRUE)]
  head(hit[order(-total_checkouts)], 1L)
}))
if (nrow(ex)) {
  sh <- fread(file.path(unp, 'run/matching/work_shards.tsv'))
  ids <- ex$work_id
  bund <- unique(sh[work_id %in% ids, shard])
  obs <- rbindlist(lapply(bund, function(s) {
    unpack_bundle(file.path(bundles, sprintf('shard-%04d-input.rds', s)), unp)
    z <- rbindlist(lapply(years, function(y) read_pq(file.path(unp, 'run/shards', sprintf('%04d', s), paste0(y, '.parquet')))[work_id %in% ids]))
    unlink(file.path(unp, 'run/shards', sprintf('%04d', s)), recursive = TRUE)
    z
  }))[format_total > 0]
  obs <- complete_zero_months(obs, totals)
  obs[, `:=`(share = checkouts / format_total, date = as.Date(paste0(period, '-01')))]
  fm <- fits[scenario == 'main' & work_id %in% ids, .(work_id, format, status, peak_month, beta, half_life)]
  cv <- merge(obs, fm[status == 'decaying'], by = c('work_id', 'format'))[period >= peak_month]
  cv[, predicted := { t <- month_index - month_number(peak_month[1]); b <- beta[1]
    z <- exp(b * (t - if (b >= 0) max(t) else min(t))); sum(share * z) / sum(z * z) * z }, by = .(work_id, format)]
  lab <- ex[, .(work_id, label = paste0(display_title, '\n', display_creator))]
  hl <- merge(fm, lab, by = 'work_id')
  hl[, txt := paste0(format, ': ', fifelse(is.finite(half_life), sprintf('%.1f mo', half_life), status))]
  hl <- hl[, .(txt = paste(txt, collapse = '\n')), by = label]
  obs <- merge(obs, lab, by = 'work_id'); cv <- merge(cv, lab, by = 'work_id')
  p <- ggplot(obs, aes(date, share, color = format)) + geom_point(size = 0.7, alpha = 0.6) +
    geom_line(data = cv, aes(y = predicted), linewidth = 0.8) +
    geom_text(data = hl, aes(x = as.Date('2010-03-01'), y = Inf, label = txt), inherit.aes = FALSE,
              hjust = 0, vjust = 1.1, size = 2.8) +
    facet_wrap(~label, scales = 'free_y', ncol = 3) +
    labs(x = NULL, y = 'Share of all checkouts in the same format', color = 'Format',
         title = 'Named bestsellers: observed monthly share and fitted post-peak decay (half-lives in months)', caption = cap) + theme
  save_plot(p, 'supp_named_examples', 13, 7.5)
  write_tsv(merge(ex[, .(work_id, display_title, display_creator, formats, total_checkouts)],
                  fm, by = 'work_id'), file.path(out, 'supp_named_examples.tsv'))
}

jsonlite::write_json(list(
  definitions = list(new_release = sprintf('print first appears >= %s + %d months and the digital edition first appears within +-%d months of print', cfg$start_month, NEW_BUFFER, SIMUL),
                     popular = sprintf('>= %d checkouts in the peak month of print and of the digital edition', POPULAR),
                     empirical_half_life = 'months from the peak to the first month whose 3-observed-month mean share <= half the peak share; censored if never',
                     trajectory = sprintf('share / own peak share, new releases with >= %d months of follow-up', FOLLOW)),
  elapsed_seconds = proc.time()[['elapsed']] - t0), file.path(out, 'supp_summary.json'), auto_unbox = TRUE, pretty = TRUE)
say('COMPLETED supplementary checks')
