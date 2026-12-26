# SAS 兼容性证据与未验证项

2026-12-26，版本 0.3.4。[扩展名称专项测试](v8-names.md)使用合成样本。已有真实 SAS 导出样本的读取证据、原生表独立对照，以及官方打印记录的写出证据。本机没有找到可运行的 Base SAS，尚未取得 SAS 进程读回本项目产物的结果。

## 可复验的证据

| 来源 | 核验方法和本次结果 | 不能推出的结论 |
|---|---|---|
| [pyreadstat 固定提交的上游测试](https://github.com/Roche/pyreadstat/blob/59583c8441d1b0025177bd99e8b0b9b8421d1a8a/tests/test_basic.py#L1037-L1043) 明确记录 dates_xpt_v8.xpt 是用 SAS 从 dates_xpt.sas7bdat 写出 | 用 pandas 直接读原生 SAS7BDAT，关闭日期转换，和 ReadStat 的原生表入口先交叉核对。MoonBit 读原始 V8 的 19 行 × 9 列全部一致。核对列名、字节宽度、标签、格式名、格式宽度与小数位。另用 ReadStat 读降版和恢复结果，逐格对照原生表 | 样本证明这个 SAS 导出文件能读。未观察原作者 SAS 会话，也不能据此保证任意 SAS 版本 |
| [同目录的 sample.sas7bdat 与 sample.xpt](https://github.com/Roche/pyreadstat/tree/59583c8441d1b0025177bd99e8b0b9b8421d1a8a/test_data/basic) | V5 列名转大写后，5 × 7 格及 7 列元数据一致。额外两份 sas.xpt5 和 sas.xpt8 读到 1 至 10，验证交付往返 | 这几份文件的 SAS 版本来自文件头，不能单凭标记认证生产者 |
| SAS [V5/V6 论文](https://support.sas.com/content/dam/SAS/support/en/technical-papers/record-layout-of-a-sas-version-5-or-6-data-set-in-sas-transport-xport-format.pdf) 和 [V8/V9 论文](https://support.sas.com/content/dam/SAS/support/en/technical-papers/record-layout-of-a-sas-version-8-or-9-data-set-in-sas-transport-format.pdf) 的 LIST 输出 | 从 ZONE 和 NUMR 取每字节的高、低半字节，重组二进制记录，独立补齐文本头。核对普通缺失与 .A、日期值 18993、文本、长格式名。V5 升版再降版，V8 降版后再恢复。从偏移 640 至末尾逐字节等于重建输入，分别 480、480、560 字节 | 文本头按布局重建。前 640 字节不属于逐字节一致的结论，三份输入为从论文还原的样例 |

以上 206 格只统计前两张表，和既有 corpus 样本有重叠，不能重复累计。原生表仅用于独立校核，库本身不支持 SAS7BDAT。支持传递格式引用，不实现 SAS 用户格式目录或格式化显示。

## 0.3.4 验证范围

参考文件脚本改用带原件的恢复，将纸面记录与样表纳入写出前核对。对 V5 参考文件先生成 V8 升版件，作为本次降版迁移的对照。准备商业 SAS 测试前，把两张输入的表名分别换成 WRONG，要求验证器在观测完全相同的情况下拒绝错误表名。另校验列类型、宽度以及 ReadStat 读到的列名和值。若在授权环境中运行，脚本还会对照 SAS 新建的 TWNAMES 原生表。准备步骤不能替代授权进程。

## 实际修复

0.3.0 的长格式记录在示例中生成了 1,120 字节，论文记录需要 1,200 字节。对照 [SAS 说明与宏入口](https://sas.service-now.com/csm/en/new-sas-transport-format-and-tools-available?id=kb_article_view&sysparm_article=KB0041592)、[XPTCOMMN](https://support.sas.com/kb/46/addl/fusion_46944_11_xptcommn_fix.sas.txt) 与 [XPT2LOC](https://support.sas.com/kb/46/addl/fusion_46944_9_xpt2loc.sas.txt) 后，修复了下列偏差。

1. V8 NAMESTR 在相对偏移 122、124 写格式名和输入格式名的长度。SAS 宏据此决定是否延后处理超过 8 字节的名字。旧生产者的零长度仍可读。若声明长名但没有对应扩展，或扩展名字长度或前缀矛盾，则拒绝。
2. 按 SAS 宏的空白惯例，空属性使用一字节空格。论文中 LABELV9 的条目长度为 10 + 11 + 47 + 12 + 1 = 81，数据区需要两条 80 字节记录。读短格式名重复项时保留内联宽度与小数位。

对应实现为 ddef0fd，回归见 [sas_wbtest.mbt](../src/sas_wbtest.mbt)。这里核对了宏读写逻辑，没有执行下载的 SAS 宏。

## 复跑

在源码根目录使用主工具链、Node 24 与 Python 3.13。

```sh
moon build --target js --release --deny-warn
python -m pip install -r requirements-dev.txt
python tools/sas_reference.py
python tools/sas_live.py --prepare
```

[参考文件脚本](../tools/sas_reference.py) 从 SAS 和 GitHub 下载固定摘要的两份论文及六份数据，冷缓存与复用缓存都已复测。数据保存在 work，也可以用 --cache 指定目录。摘要或打印布局改变会失败。不会运行压缩包里的代码。最后一条命令只检查供 SAS 使用的合成文件，明确输出 NOT RUN。

## 需要有授权的本机 SAS 9.4 环境

在含 XPORT 引擎及可自动加载 LOC2XPT、XPT2LOC 的本机 Base SAS 上使用以下入口。可用 --sas 指定实际可执行文件路径。不能用 Python 或第三方 XPT 读写器替代这个检查。

```sh
python tools/sas_live.py
```

[执行器](../tools/sas_live.py) 创建独立 work/sas-run-*，使用三条虚构出货记录及两行带扩展名称的数值记录。运行[批处理程序](../tools/sas_roundtrip.sas)，用 XPORT 引擎读取 V5，用 XPT2LOC 读取携带 LABELV9 的恢复表。核对字段、宽度、标签、长格式、行序及 .A 和 ._。SAS 另行创建原生表并用 PROC COPY 和 LOC2XPT 写三份新 XPT，交给 MoonBit 和独立读者验证。只有进程成功、三次读入标记及版本齐备、日志检查通过、导出结果相符，才写 verified.json。失败后保留现场。该批处理本身仍待真实 SAS 验证。

扩展名称用例要求 SAS 宏能读写 VALIDVARNAME=ANY，单独验证 `a b`、`a_b`、`a-b` 及 .A 和 ._，缺少 TW_VERIFIED recent.twnames 即拒绝通过。不同宏版本可能有限制。

本机未找到 SAS 可执行文件。准备步骤通过，调用实际入口非零退出，未生成 verified.json。此项状态为**未验证**。
