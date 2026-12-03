#!/usr/bin/env Rscript
# Re-draws the report figures from the result tables (small TSVs only; no raw data).
# Usage: Rscript report_figures.R SUPP_OUT PIPELINE_RESULTS OUT_DIR
args <- commandArgs(TRUE)
supp <- args[1]; res <- args[2]; out <- args[3]
suppressPackageStartupMessages({ library(data.table); library(ggplot2) })
dir.create(out, recursive = TRUE, showWarnings = FALSE)
theme <- theme_minimal(base_size = 12) + theme(panel.grid.minor = element_blank(), plot.caption = element_text(hjust = 0, size = 9))
cols <- c(print = '#619CFF', ebook = '#00BA38', digital_audio = '#F8766D')   # same as the pipeline figures
labs_fmt <- c(print = 'Print', ebook = 'Ebook', digital_audio = 'Digital audiobook')
save <- function(p, name, w, h) {
  ggsave(file.path(out, paste0(name, '.png')), p, width = w, height = h, dpi = 200)
  ggsave(file.path(out, paste0(name, '.pdf')), p, width = w, height = h)
}

# 1. popular new releases: average share relative to own peak, by months since release
tp <- fread(file.path(supp, 'supp_traj_popular_since_release.tsv'))
tp[, row := fifelse(grepl('pre-pandemic', cohort), 'Released 2010-07 to 2016-12\n(first 3 years before COVID)', 'Released 2010-07 to 2022-02')]
tp[, row := factor(row, levels = c('Released 2010-07 to 2022-02', 'Released 2010-07 to 2016-12\n(first 3 years before COVID)'))]
tp[, col := fifelse(pair == 'print vs ebook', 'Print vs ebook', 'Print vs digital audiobook')]
tp[, col := factor(col, levels = c('Print vs ebook', 'Print vs digital audiobook'))]
p <- ggplot(tp, aes(months_since_release, mean, color = format, fill = format)) +
  geom_ribbon(aes(ymin = mean - 1.96 * se, ymax = mean + 1.96 * se), alpha = 0.2, color = NA) +
  geom_line(linewidth = 0.9) + facet_grid(row ~ col) +
  scale_color_manual(values = cols, labels = labs_fmt) + scale_fill_manual(values = cols, labels = labs_fmt) +
  scale_x_continuous(breaks = c(0, 6, 12, 18, 24, 30, 36)) +
  labs(x = 'Months since release', y = 'Share of checkouts, relative to the format\'s own peak',
       color = NULL, fill = NULL, title = 'Popular new books: digital editions fade more slowly than print',
       caption = paste('Same book in both formats; print and digital first appear within 3 months of each other.',
                       'Popular: at least 10 checkouts in the peak month of both formats.',
                       'Share = checkouts / all checkouts of that format in the month. Bands: 95% CI of the mean.', sep = '\n')) +
  theme + theme(legend.position = 'top')
save(p, 'fig_popular_trajectory', 10, 7.5)

# 2. half-life ratio to print: by sample and scenario
fe <- fread(file.path(supp, 'supp_fe_comparison.tsv'))
main_subsets <- c(all_pipeline = 'All matched books', drop_window_start = 'Excluding books already\ncirculating in early 2010',
                  new_release = 'New releases', new_release_popular = 'Popular new releases')
a <- fe[subset %in% names(main_subsets)]
a[, sample := factor(main_subsets[subset], levels = rev(main_subsets))]
a[, scen := fifelse(scenario == 'main', 'All months', 'COVID months removed (2020-03 to 2021-12)')]
a[, fmt := factor(labs_fmt[format], levels = labs_fmt[c('ebook', 'digital_audio')])]
p <- ggplot(a, aes(ratio_to_print, sample, color = scen)) +
  geom_vline(xintercept = 1, linetype = 2, color = 'grey40') +
  geom_errorbar(aes(xmin = ci_low, xmax = ci_high), width = 0.25, orientation = 'y', position = position_dodge(width = 0.5)) +
  geom_point(size = 2.2, position = position_dodge(width = 0.5)) + facet_wrap(~fmt) +
  scale_x_log10(breaks = c(0.9, 1, 1.25, 1.5, 1.75)) + scale_color_manual(values = c('grey20', '#D55E00')) +
  labs(x = 'Half-life relative to the same book in print (> 1 = fades more slowly)', y = NULL, color = NULL,
       title = 'How much longer digital editions stay in demand',
       caption = 'Book fixed-effects regression of log half-life; 95% CIs clustered by book.\nThe print closure in Apr-Jul 2020 (43-88 print checkouts a month) biases "All months" toward digital.') +
  theme + theme(legend.position = 'top')
save(p, 'fig_ratio_by_sample', 10, 5.5)

# 3. release-cohort trend (COVID months removed)
co <- fe[grepl('cohort', subset) & scenario == 'omit_pandemic']
co[, cohort := c('2010-07..2013-12' = 'Jul 2010-2013', '2014-01..2016-12' = '2014-2016', '2017-01..2019-12' = '2017-2019', '2020-01..2022-12' = '2020-2022')[sub('new_release_cohort_', '', subset)]]
co[, cohort := factor(cohort, levels = c('Jul 2010-2013', '2014-2016', '2017-2019', '2020-2022'))]
co[, fmt := factor(labs_fmt[format], levels = labs_fmt[c('ebook', 'digital_audio')])]
p <- ggplot(co, aes(cohort, ratio_to_print, color = fmt, group = fmt)) +
  geom_hline(yintercept = 1, linetype = 2, color = 'grey40') +
  geom_errorbar(aes(ymin = ci_low, ymax = ci_high), width = 0.15, position = position_dodge(width = 0.3)) +
  geom_point(size = 2.4, position = position_dodge(width = 0.3)) + geom_line(position = position_dodge(width = 0.3)) +
  scale_color_manual(values = setNames(cols[c('ebook', 'digital_audio')], labs_fmt[c('ebook', 'digital_audio')])) +
  scale_y_log10(breaks = c(0.9, 1, 1.1, 1.2, 1.3, 1.4)) +
  labs(x = 'Release period', y = 'Half-life relative to print', color = NULL,
       title = 'New releases by release period (COVID months removed)',
       caption = 'Book fixed-effects ratios with 95% CIs; new release = print and digital first appear within 3 months.') +
  theme + theme(legend.position = 'top')
save(p, 'fig_ratio_by_cohort', 8, 5)

# 4. digital share of book checkouts by year
ds <- fread(file.path(supp, 'supp_digital_share_by_year.tsv'))
dl <- melt(ds[, .(year, Ebook = ebook / (ebook + digital_audio + print), `Digital audiobook` = digital_audio / (ebook + digital_audio + print))],
           id.vars = 'year', variable.name = 'format', value.name = 'share')
p <- ggplot(dl, aes(year, share, fill = format)) + geom_col(width = 0.8) +
  scale_fill_manual(values = c(Ebook = unname(cols['ebook']), `Digital audiobook` = unname(cols['digital_audio']))) +
  scale_y_continuous(labels = function(v) paste0(round(100 * v), '%'), limits = c(0, 1)) +
  scale_x_continuous(breaks = seq(2010, 2025, 2)) +
  labs(x = NULL, y = 'Share of all book checkouts', fill = NULL, title = 'Digital formats\' share of SPL book checkouts',
       caption = '2024 lacks May-June (missing in the source data); 2025 covers January-February only.') +
  theme + theme(legend.position = 'top')
save(p, 'fig_digital_share', 8, 4.5)
file.copy(file.path(res, 'figures', 'monthly_format_totals.png'), file.path(out, 'fig_monthly_totals.png'), overwrite = TRUE)
file.copy(file.path(res, 'figures', 'monthly_format_totals.pdf'), file.path(out, 'fig_monthly_totals.pdf'), overwrite = TRUE)
cat('report figures written to', out, '\n')
