# 复验记录

## 0.4.0 验收复验

工具链固定为 moonc `1.0.0-rc3+59b6157b9`。RC3 将仅有私有字段的公开结构体提示为警告。将导入、转码、稀疏读取三个计划改成不透明类型，公开构造入口和方法不变。独立包通过实际导入、输出、转码宽度和列投影验证三个 API。`moon run src/demo --deny-warn` 对比普通交付和扩展名称示例，出现错列或观测变化会失败。完整证据路径见[九项验收对照](acceptance.md)。

### 从 RC2 迁移到 RC3

本轮针对上版 `3f74f7c` 的 RC2 检查失败。原始三后端 `moon check --deny-warn` 在首轮报出 114 条错误，另有 JS 导出配置警告。采用前置 `#derive`、`write_bytesview`、`capacity=`、`#export_name` 和可执行包声明，移除对 20、27 和隐式方法提升警告的豁免。主工具链的检查、构建、测试与示例均启用 `--deny-warn`，复验脚本还会拒绝构建工具输出的警告。

- 复跑 `moon fmt --check`、`moon check --target js,wasm-gc,wasm --deny-warn`、`moon build --release --target js,wasm-gc,wasm --deny-warn` 和 `moon test --target js,wasm-gc,wasm --deny-warn`。三个后端各 95 项，新增 [JSON 深度边界](../src/precision_wbtest.mbt)。字典和查询在解析前按容器限制到 64 层，不把引号内的括号、反斜线和转义引号计入深度。第 65 层或重复键须报错。
- `python tools/recheck.py` 检查生成接口是否改变，按真实压缩包新建下游工程。新建工程也启用严格检查，防止库已更新、消费者仍在使用弃用配置。RC3 运行离线页、两份 CDC 表和两种第三方读取器的对照。与前版一样，SAS 引用文件和实机运行结果分开记录。
- 0.4.0 调整主工具链要求，旧版本发布物保持原样。

## 旧编译器复验

以下仅供需要旧编译器的使用者参考。竞赛验收和两个 CI 任务均使用 RC3。

0.10.17 无法解析 `#derive`。保留一套手写源码，由[导出工具](../tools/legacy.py)将派生声明、旧参数名和隐式提升的 trait 方法转换为旧编译器支持的明确声明。两个版本均使用同一份业务实现和测试。请用 0.10.17+093cb8f9c 从仓库根目录执行，目标目录必须尚不存在。

```sh
python tools/legacy.py ../transferweave-010
python ../transferweave-010/tools/recheck.py
```

脚本只在新目录里用 0.10.17 排版和生成接口，随后运行三后端严格检查。导出总会保留打包排除规则，防止把临时 HTML 和数据写入包。安装有 Git 且父仓库忽略该路径或没有父仓库时，脚本在新目录初始化一个空 Git 仓库，以便旧打包器识别规则。无提交、远端或上传。旧编译器的测试针对导出副本，无法用它直接构建未转换的 0.4.0 源码。

## 0.3.5 新增复验

主工具链三个后端各 94 项。先构建 JS，再运行 `node tools/stress.mjs` 统计读取回调。下表使用 Node 24.22.3、两个 25,000 行的输入，每行 24 字节。数字是每次比较两侧合计的实际回调次数，含元数据读取，不能解释为运行时间倍数。

| 比较方式 | 0.3.4 | 0.3.5 |
|---|---:|---:|
| 顺序 | 50,024 | 44 |
| 唯一键且两侧行序相同 | 50,044 | 64 |

基准用同一份脚本和两个版本的桥接产物。旧版仅放宽读取次数断言。新版单次最大请求 65,520 字节。乱序键会切断连续区间，读取次数取决于排列。另测试行宽不同、超过 64 KiB 的单行、跨块变更、缺行和损坏单元格。

`python tools/oracle.py` 使用 Python Fraction 按原始字节构造独立预期，覆盖 2 至 8 字节数值、正负数、极端指数和 7 组容差。共比对 7,168 个分类。新增用例还覆盖 390 字节相同前缀后的差异、短侧恰好结束，以及严格对比模式的退出码。详见[测试脚本](../tools/oracle.py)。

## 0.3.4 新增复验

主工具链三个后端各 86 项。新增[原件核验](../src/reference_wbtest.mbt)及[无损 CSV 和清单反例](../src/roundtrip_edges_wbtest.mbt)。另用 ReadStat 交叉检查的 CDC 合表和独立 V8 样表复测只读核验及写出前核验。在普通与分段模式下，末行字节不同均拒绝写出。浏览器两份示例都实际生成同字节 V5，验证仅凭清单无法确定原表名。仅扩展了 SAS 参考检查及实机验证的输入准备，未在商业 SAS 中执行。

## 0.3.3 新增复验

扩展表名的三个新用例在修复前均失败。主工具链在 JS、Wasm GC 和 Wasm 各通过 81 项。新增[第三方写入和独立读回](v8-names.md)及[离线原件核对](lab.md)。浏览器验证包含错批次、双精度显示相同但底层字节不同、预览外第 9 行第 33 列被改动，以及实际下载文件的字节比对。商业 SAS 运行状态仍为未验证。

## 0.3.2 新增复验

在原验证流程中新增[字段名测试](v8-names.md)，涵盖名称槽读写、合法别名保护、分段、追加、跨编码、离线页、独立 ReadStat 读回和下游新模块。2026-12-26 主工具链的 JS、Wasm、Wasm GC 每个后端均通过 78 项测试。Chrome 与 Edge 断网复验通过。上游样本 11 例、685 个逻辑单元格，SAS 原生表两组共 206 个值，样本有重叠。授权 SAS 进程尚未验证。

## 公开交付复验

[GitHub Actions](../.github/workflows/check.yml) 的两项任务都核对 `moonc v1.0.0-rc3+59b6157b9`。check 任务验证检查、构建、单元测试、独立写入、第三方读取、离线页面和生成接口。downstream 任务用临时数据检验包内文件清单，在全新项目验证公开接口，主分支额外从 Mooncakes 安装。CDC 两份表可另行运行 `python tools/recheck.py --nhanes`。

## 早期本地结论

本地 0.3.1 的工程基线为 `a20ca8a`。2026-12-22 在 Windows x64 用 git clone --no-local 创建全新副本，检查工作树为空，再运行以下命令。可追踪输出保存在 [clean-0.3.1.txt](clean-0.3.1.txt)，旧版存档见 [0.3.0](clean-0.3.0.txt)、 [0.2.0](clean-0.2.0.txt) 与 [0.1.0](clean-run.txt)，已替换本机用户路径并节选长 JSON。历史日志来自更名为正式模块之前的本地测试。日志内提交号与公开历史对应关系见[提交映射](history.md)。

主环境是 moon 0.1.20261021、moonc 0.10.17+093cb8f9c、Node 24.24.0、Python 3.13.7。测试依赖固定在 requirements-dev.txt。仓库只对当时工具链的 implicit_impl_as_method 迁移警告作配置。格式检查、接口差异和其余严格警告均纳入复验。

```sh
moon fmt --check
moon check --deny-warn
moon build --deny-warn
moon test --deny-warn
moon check --deny-warn --target js
moon build --release --target js --deny-warn
moon test --deny-warn --target js
moon run src/demo --target js
moon info
git diff --exit-code -- "*.mbti"
node tools/stress.mjs
python tools/lines.py
moon package
python tools/consumer.py
python -m pip install -r requirements-dev.txt
python tools/oracle.py --nhanes
python tools/corpus.py
python tools/sas_reference.py
python tools/sas_live.py --prepare
python tools/build_lab.py
```

也可在解压目录运行 `python tools/recheck.py --nhanes`。浏览器额外验证见[离线页说明](lab.md)，生态对照单独采用 RC2 编译器，见[对照实验](research.md)。

另逐次将上述 js 目标替换为 wasm-gc 和 wasm。全部通过，各 70 个测试。接口基准取默认后端，bridge 为 Node 和离线页面提供 JS 导出。tools/consumer.py 将 moon package 实际产物解压，在临时 moon.work 中仅声明解压包和另一个独立模块，经 JS 与 Wasm GC 调用读写、筛选、迁移、恢复、合表和对比。此处验证的是本地包，不是远程依赖解析。

## 关键结果

- 入口 `tools/oracle.py` 使用 pyreadstat 1.3.8 写独立 V5、V8 与 LABELV9 样本，检查长名冲突、DATE9. 和 LONGLONGFMT10.2、标签及反向可读性。1,025 × 5 个数值与缺失位置逐格等于 ReadStat 的结果。V5 的 3 行短表不提供行数时按预期拒绝，行数提示 1 被拒绝，提示 3 可读。
- [CDC DEMO_J](https://wwwn.cdc.gov/nchs/data/nhanes/public/2017/datafiles/DEMO_J.htm) 为 9,254 × 46，[BMX_J](https://wwwn.cdc.gov/nchs/data/nhanes/public/2017/datafiles/BMX_J.htm) 为 8,704 × 21。两表按 SEQN 左联，匹配 8,704 行，仅左侧 550 行，右侧无余行。独立 ReadStat 读入并用 pandas merge 建参照，逐格核对 610,764 个原始值和 9,254 个来源标记。合表再做 V8 → V5 → V8 后字典和全部观测字节相等。
- 为验证按名称追加，另由 ReadStat 把 DEMO_J 按原始行序分成 4,103 行与 5,151 行两份 V8。人为增加宽度为 1 和 12 字节的 Dispatch，反转第二批列序。append 加来源列 BatchNo 后与独立 pandas 拼接结果的 9,254 × 48 共 444,192 格一致。这两批是派生测试数据。
- pandas 3.1.0 的独立 read_sas 对 DEMO_J 的 18,308 个八字节全零字段读出 2 的负 260 次方。工具验证每一处的文件偏移、原字节均为零及 ReadStat 返回 0，保留差异，以文件编码、手算零值和 ReadStat 为依据。未放宽整表对比的精度。分组均值及样本标准差另按相对容差 1e-12 检查。
- `tools/stress.mjs` 在内存中构造 5,000 行、每行 4,112 字节的单表，共 20,561,200 字节。扫描末 200 行，对 flag=2 的 66 行只返回 id。记录宿主 read 调用字节总和，普通方式 823,680，稀疏方式 3,408，结果逐项一致。两者均含目录读取，观测区分别为 822,400 与 2,128。另跑全表 verify，最大单次读取 61,680 字节。该数字不代表峰值内存或一般查询速度。
- 在固定小文件上用确定性种子做 2,500 次字节变异，1,809 次得到受控错误，没有越界请求或运行时崩溃。其余变异可能落在保留区或产生另一个合法值，不能据此声称能检测一切损坏。
- 统计工具只看 src 的 .mbt 实现，排除 demo、常规与白盒测试、空行、注释和三行内嵌 JS 表达式。共 6,473 行，进一步去除只含标点的行后为 5,267。测试、文档、自动生成接口、Python 和 Node 宿主均未充当规模依据。

## 0.3.1 SAS 兼容性

见 [SAS 证据与复测入口](sas.md)。两个独立原生表读者与 MoonBit 的 XPT 入口核对 206 格。SAS 论文的三个重建样例从偏移 640 起分别核对 480、480 和 560 字节。实机批处理只完成输入准备，正式执行未找到 SAS，保留未验证状态。

## 0.3.0 精度复验

执行 `python tools/oracle.py`。exact_order 在既有 V8 框架中直接写入 770 对指定尾数和指数的原始 IBM 数值。独立使用 Python Fraction 对照 7 个条件的完整行号，覆盖两种符号、指数端点、跨指数相邻值以及向偶数舍入的中点。普通读取、稀疏读取、组数及逐组计数、频数和原值整数性一致。另用 Python 的整数解析核对 view、sparse、lookup 输出。独立包消费者复测低位筛选、分组和对比。Chrome 和 Edge 验证改动一位的样本显示 ≈ 1001，命令行对比报告只有一格低位差异。

## 0.2.0 外部样本和失败回归

[corpus.py](../tools/corpus.py) 核对 11 份外部输入的固定摘要。8 张单表共 685 格。每张表校验列名、行序和值，V5 先升版，随后生成 V5 和恢复版。另用 Python 从 OBS 标记后直接切取观测区，与两端原始字节逐段比较。datetime.xpt、test2.xpt 含多个成员，example.xpt 含零个字段，三者均按范围拒绝。

- 旧版 403cfa2 在 dates_xpt_v8.xpt 的字节 864 拒绝偏移。该表带 SAS 9.1 和 LIN X64 标记。修复后 19 × 9 格与独立读者一致，包括夹在数值字段间的文本日期。文件头标记无法证明商业软件认证。
- 同版在 selik/xport 的样本字节 646 拒绝零基编号。修复后按其独立测试期望核验 4 × 6 格及第 4、5 列的标签。该例按 UTF-8 解码雪人字符。ReadStat 对零基扩展的标签归属有差异，因此只在其余 7 张表上以它为列标签参照。4 至 5 行均符合物理长度，依据上游预期显式提供 4 行。见[描述符回归](../src/descriptor_wbtest.mbt)。
- [精度回归](../src/identity_wbtest.mbt) 覆盖 CSV 数字 9007199254740993 被舍为邻号、IBM 原值末位差异被修订旧值检查忽略、尾空格键冲突。CLI 用手算的 41f0000000000000 加一位构造近似 15，拒绝错误前置条件，原始字节仍能往返。三类错误均检查无输出及无暂存残留。
- [记录头文本回归](../src/marker_wbtest.mbt) 在合法文本中放入 MEMBER 前缀。未配对文件仍保守拒绝，清单验证后普通及分段交付均能还原，改动一字节后写出次数为零。
- 浏览器实测 Chrome 159.0.8154.110 与 Edge 159.0.4402.72。两端均验证下载文件、跨入口还原、改动副本拒绝、行数提示、宽字符分段以及 390 像素视口。Chrome 额外核验本机 DEMO_J 全部 425,684 格。两次测试中 Playwright 观察到页面 HTTP(S) 请求数和页面脚本错误数均为零。

## 尚未验证或已知限制

- 在本机 0.10.17 环境把源码 ZIP 解压到外层 Git 仓库忽略的 work 下时，moon package 返回成功但 ZIP 为零条目。相同 ZIP 在普通目录解压后可完整打包。consumer.py 要求关键文件齐全并与当前源码内容相同。不要在上级仓库忽略的目录中解压复验。交接快照的展开工程使用独立本地克隆，源码 ZIP 不含 Git。
- Windows Native 未列入本项目承诺。商业 SAS 尚未对本库输出执行双向实测。新机器下载公共输入和依赖取决于远端服务的可用性。
- 截止日和复审结果以赛事方通知为准。项目工程测试独立于赛事验收。
