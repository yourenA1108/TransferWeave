# 选题调查与技术去留实验

调查日期为 2026-12-21，结论限于当时可见包、仓库和可运行的公开源码。

## 需求与查重

[CDC NHANES 数据入口](https://wwwn.cdc.gov/nchs/nhanes/continuousnhanes/faq.aspx) 以 XPT 发布调查表，表与字段另有字典。读取者实际面对跨表关联、字段保留和编码解释问题。[美国国会图书馆 V8 格式记录](https://www.loc.gov/preservation/digital/formats/fdd/fdd000467.shtml) 说明了长名与标签扩展。[ReadStat](https://github.com/WizardMac/ReadStat) 和 [pyreadstat](https://github.com/Roche/pyreadstat) 提供独立跨语言参照。本项目直接处理公开 V5 文件，V8 互操作使用 ReadStat 生成文件和多个仓库保存的上游样本，详见[逐格核验记录](verification.md)。没有外部客户签约或用户访谈证据，尚未证明市场规模。

读取 [Mooncakes 模块索引](https://mooncakes.io/api/v0/modules) 的 4,617 条记录，检索名称、说明、关键词及仓库。词组包括 SAS、XPORT、XPT、CDISC、NHANES、ReadStat、统计数据和 SAS7BDAT。补查文档与 GitHub，防止模块元数据漏掉子功能。

- [GitHub XPORT language:MoonBit](https://github.com/search?q=XPORT+language%3AMoonBit&type=repositories) 当次命中 MoonXPT。扩大到 XPORT MoonBit in:readme 后还出现 MoonFrame 和 [Quietcatalpa/sas7bdat](https://github.com/Quietcatalpa/sas7bdat)，后者处理另一种容器。另查 LABELV8、LIBV8、SAS XPT MoonBit 和 XPORT MoonBit 黑客松。统计时没有查到名为 TransferWeave 的仓库。
- [往届季度获奖名单](https://moonbitlang.github.io/Hackathon2026/quarterly-winners-aug-oct.jpg) 和用户提供的项目名单指向 MoonFrame。无法获取完整的当月在审名单，未公开仓库和未被检索系统收录的功能仍可能重复。

## 同一文件实验

选用 pyreadstat 1.3.8 写两个 3 行 3 列文件。V5 用 FIRST、SECOND、TXT。V8 用 long_shared_first、long_shared_second、txt。V8 首列有超过 40 字节的标签，次列有 DATE9. 格式。两文件都有数值零、负值、普通缺失、三字节字符串。另由独立工具写 LABELV9 的 LONGLONGFMT10.2 文件。

| 对照对象 | 实验入口 | V5 / V8 | 证据范围 |
|---|---|---|---|
| [MoonFrame 0.10.0](https://github.com/ihb2032/MoonFrame/blob/4012aa967407557227240d5cf7194ce81f903e40/internal/xport/read.mbt#L60-L76) | internal/xport 的 read_xport_frame | 接受 / 在 LIBV8 拒绝 | 内部读取器，公开 [io/sas.mbt](https://github.com/ihb2032/MoonFrame/blob/4012aa967407557227240d5cf7194ce81f903e40/io/sas.mbt) 调用该路径 |
| [MoonXPT 0.1.0](https://github.com/any07557-wq/-MoonXPT/blob/bad7ec0158c5585b3a2ba1b0fe99528cfa1ffd7a/metadata.mbt#L37-L40) | read_library(input_from_bytes(...)) | 接受 / 版本拒绝 | 仅验证库头入口，未跑原生 CLI |
| TransferWeave | verify、migrate、restore、compare | 都接受 | V5 明示 3 行，V8 读取 OBSV8 行数。独立工具核验两端 |

复跑前按 README 编译 JS 并安装验证依赖，随后用 moonc 1.0.0-rc2+ca74ebe6d 执行 `python tools/competitors.py`。脚本从 GitHub 取两份固定提交、核对 ZIP 注释的提交号。在隔离模块中保留目标包原始生产源码和所需导入，仅注入读同一份字节的白盒调用。未运行两个完整项目及其全部依赖。0.10.17 无法编译对照版 MoonFrame 的部分新语法，对照运行采用 RC2。

0.4.0 候选复测将两套外部读取入口分别编译到 JS、Wasm 和 Wasm GC，移除给外部模块附加的警告配置。六种组合分别验证四项行为，合计 24 项通过。每种组合都接受基准 V5，拒绝基准 V8 及出货 V8，并正确读取本库交付的出货 V5。这是固定源码和样表下的交接结果，不代表其他入口和后续版本。外部模块沿用编译器默认警告选项，严格零警告的结论仅适用于本库和下游示例。

## V5 下游交接实测

2026-12-22 复查 [Mooncakes](https://mooncakes.io/api/v0/modules) 的 4,676 条模块记录。以 XPORT、XPT、SAS、SAS7BDAT、MoonFrame、MoonXPT、ReadStat、NHANES 和本项目名按独立词检索名称、描述、关键词。GitHub 的 [XPORT README 检索](https://github.com/search?q=XPORT+in%3Areadme+language%3AMoonBit&type=repositories) 返回 MoonFrame、MoonXPT 和本项目。元数据检索仍会遗漏包内子功能。

用 `examples/input.csv` 和 `examples/import.json` 生成另一张 V8。两个固定读取入口都对原件给出版本错误。运行 CLI 的 `migrate` 后，只把 V5 字节给下游读取器，JSON 保留在发送方。三列顺序为 SHIPMENT、SHIPMEN1、WAREHOUS。两种读取器各校验全部 9 格及列名。

* MoonFrame 用 `read_xport_frame` 读回 1001 至 1003、英文及南京、广州。第二列依次是 null、1、null，符合该入口对特殊缺失值的约定。
* MoonXPT 额外走 `Reader::new` 和 `next_row`。以 17 字节分块，明确指定 3 行。第二列为 .A、1、._，字符字段按 UTF-8 原字节及空格填充核验。未测试该工具的中文解码界面。
* TransferWeave 用配套 JSON 和同一份 V5 恢复 V8，三行字典及观测对比相同。将 North, bay 1 改成 North, bay 2 后，原清单无法通过 CRC 检查，目标文件不存在。CRC 用于发现意外改动，不能证明发送方身份。

在 moonc 1.0.0-rc2 下安装 `requirements-dev.txt`，执行 `python tools/recheck.py` 和 `python tools/competitors.py`。对照归档先核对提交号，并按相对路径和文件内容计算固定 SHA-256，再编译所需源码。GitHub 根据标签或提交号生成不同名称的顶层目录，校验只排除这一层目录名。两份 V8 都必须命中明确版本错误，其他异常不能充当拒读证据。任何一个 V5 交接断言失败，脚本退出失败。

## 独立价值与替代路线

需要的交付物是 V5 文件、可恢复字典和原始观测对比。直接调用上述 V5 工具无法接收 LIBV8。仅替换头字符串会错读表名宽度、长标签和观测起点。转 DataFrame 再写出时，特殊缺失类型、原始格式及非精确 IBM 尾数需额外通道保存。可向已有库贡献 V8 入口，但底层按字节取数、交接清单和分段列恢复并不依赖 DataFrame，因而选择独立的轻量库。可把输出 V5 作为现有工具的输入。

对已有 Python 或 C 环境，ReadStat 是成熟的直接选择。绑定需要额外运行时或二进制部署，移植整套读写器超出当前单表目标。这里根据 SAS 记录布局自行实现 MoonBit 编解码，以外部工具对照。若未来已有包在相同后端拿同一文件完成长名、扩展格式、标签缺失和非精确 IBM 位的双向交接，应重新考虑独立建包或向上游贡献适配层。
