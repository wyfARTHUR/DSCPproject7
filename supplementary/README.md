# 补充检查与报告结果

报告里除流水线默认输出以外的数字和图，都来自这个目录：新书、热门新书、按上架时期分组、副标题别名、上架后的平均曲线、拟合优度复查。这里的代码只读流水线的输出，不改流水线本身。分析过程和结论见 [FINDINGS.md](FINDINGS.md)。

`results/` 里存的是 2026-11-28 在 CHTC 上正式运行的结果。代码是本仓库提交 `ff4cec9` 的流水线，配置用默认值。

## 报告里的数字从哪来

| 报告里的内容 | 文件 |
|---|---|
| 全部书、去疫情后的比值：电子书 0.92，有声书 1.12 | `results/pipeline/format_comparison.tsv`，`scenario` 为 `omit_pandemic` 的行 |
| 用全部月份时的比值：1.03、1.24 | 同上，`scenario` 为 `main` 的行 |
| 新书 1.04、1.35；热门新书 1.36、1.58 | `results/supp/supp_fe_comparison.tsv`，`subset` 为 `new_release`、`new_release_popular` |
| 按上架时期：2010–2013 年 0.88，之后 1.02–1.04 | 同上，`subset` 以 `new_release_cohort_` 开头的行 |
| 副标题别名修复后变化不到 0.015 | `results/pipeline_alias/format_comparison.tsv` 与 `results/pipeline/format_comparison.tsv` 对比 |
| 热门新书上架后的平均曲线 | `results/supp/supp_traj_popular_since_release.tsv`，图 `results/figures/fig_popular_trajectory.png` |
| 拟合优度中位数 0.50–0.66 | `results/supp/supp_fit_quality.tsv` |
| 拟合优度按峰值借阅次数分组、噪声上限、换模型对比 | `results/r2_diagnostics/` |
| 数字格式占比逐年变化 | `results/supp/supp_digital_share_by_year.tsv`，图 `results/figures/fig_digital_share.png` |
| 各作业的用时和资源 | `results/records/condor_usage.tsv` |

## 文件

| 文件 | 作用 |
|---|---|
| `supp_checks.R` | 补充检查主脚本。在新书、热门新书、各上架时期上重做作品固定效应比较；算不依赖模型的"跌到峰值一半"的月数；画上架后的平均曲线；统计电子版中途断档；画具名畅销书示例 |
| `make_subtitle_overrides.R` | 生成副标题对照表：同一作者下，书名只差 "a novel"、"a memoir" 这类结尾的纸质键和数字键并为同一部作品 |
| `subtitle_overrides.tsv` | 生成好的对照表，5,558 行，格式与 `config/match_overrides.tsv` 相同 |
| `r2_diagnostics.R` | 拟合优度复查：按峰值借阅次数分组的 R²、泊松噪声下 R² 的上限、"指数加底线"和幂律模型的对比、峰值尖峰是否影响结论 |
| `report_figures.R` | 从结果表画报告用图 |
| `make_fake_run.R` | 造一份小的模拟数据，格式和真实输出相同，用来测试 `supp_checks.R` |
| `condor_usage.py` | 从 HTCondor 日志汇总每个作业的用时、内存、磁盘 |
| `supp.sh`、`chtc/supp.sub` | 在执行节点上运行 `supp_checks.R` 的启动脚本和提交文件 |
| `chtc/alias.dag` | 副标题修复版只重跑合并、拟合、比较三步的 DAG |

## 怎么复现

以下命令都在仓库根目录开始执行，R 都在流水线的容器里运行。

1. **跑流水线。** 按 [CHTC.md](../CHTC.md) 建容器、写好 `config/chtc.env`，然后：

   ```sh
   bash chtc/prepare.sh all chtc_runs/run_auto1
   cd chtc_runs/run_auto1 && condor_submit_dag all.dag
   ```

2. **补充检查。** DAG 结束后，在同一个运行目录：

   ```sh
   condor_submit -append "container_image = $(cat container_image.txt)" ../../supplementary/chtc/supp.sub
   ```

   结果返回到运行目录的 `supp_out/`。

3. **副标题修复版。** 先从匹配包里解出 `run/matching/catalog_variants.parquet`，解包函数是 `chtc/bundle.R` 里的 `unpack_bundle`，再生成对照表：

   ```sh
   Rscript supplementary/make_subtitle_overrides.R . catalog_variants.parquet supplementary/subtitle_overrides.tsv
   ```

   临时把它复制成 `config/match_overrides.tsv`，运行 `bash chtc/prepare.sh all chtc_runs/run_alias1`，然后把 `config/match_overrides.tsv` 恢复原样。把已有运行目录里的 `year-*.rds` 拷进新目录，复制 `supplementary/chtc/alias.dag` 过去并提交。别名不影响年度阶段，所以年度结果可以复用。

4. **报告用图。**

   ```sh
   Rscript supplementary/report_figures.R 补充检查的supp_out目录 运行目录/results/run/results 输出目录
   ```

5. **拟合优度复查。** 抽几个分片即可，几分钟跑完：

   ```sh
   Rscript supplementary/r2_diagnostics.R . chtc_runs/run_auto1 r2diag 7,11,23,29
   ```

## 运行说明

- 默认配置没有启用副标题对照表，所以仓库默认跑出来的结果和报告的主数字一致。对照表只用于敏感性分析。
- 正式运行时，年度作业提交后用 `condor_qedit` 把请求改成 1 核、4 GB 内存、6 GB 磁盘，实测用量见 `results/records/condor_usage.tsv`。
- 同一套代码和容器在 OSPool 上又完整跑了一遍，比值和 CHTC 的结果一致到小数点后 9 位。
- 容器 `dscp-r-v2.sif` 的 SHA-256 是 `cdcba1ff806d166062a6b1ef180062a52172c931ff2eaf5238132995359f076f`，内含 R 4.6.2、data.table 1.18.6.1、arrow 26.0.1.1。
