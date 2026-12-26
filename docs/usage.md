# 使用手册

## 输入、输出与错误

构建 `moon build --target js --release --deny-warn`，再执行 `node tools/xpt.mjs 动作 输入文件... --options "@选项.json"`。选项也可传内联 JSON 对象。选项文件使用 UTF-8，根对象省略 op。每次运行只输出一个 JSON 结果。出错时进程非零退出并在标准错误显示原因。compare 默认返回 0 并报告是否一致。脚本可检查 identical 或显式加 `--fail-on-difference`。

输出文件通过 `--out 新路径` 指定，父目录须存在。工具在同目录暂存数据，再通过文件系统硬链接建立新文件名，拒绝覆盖旧文件。请使用支持硬链接的 NTFS 或常规 Linux 文件系统。进程异常终止或断电时可能留下临时目录或未配对的文件。多文件发布无法保证跨文件原子性，接收端应先验证配套清单。

单表输入可指定 encoding、rows、single_dataset。可用 utf8、ascii、latin1、windows-1252。多表动作的 inputs 数组按文件顺序分别传这些选项。rows 为确切观测数。只在能从交付记录确认单成员时设置 single_dataset 为 true，以跳过无行数文件的附加成员扫描。读者仍须提供有歧义的行数。行号、位置和输入表编号从 0 开始，append 新增来源列的值从 1 开始。

## 读取和筛选

| 动作 | 结果及选项 |
|---|---|
| inspect | 字典、来源信息、数据起点、最小和最大可能行数及声明值。只检查结构 |
| verify | 解码全部字段。budget 控制批读目标字节数 |
| view / count | 返回选中的行和带类型值 / 只计数。view 默认最多 1,000 行，maximum 至多 10,000 |
| sparse | 两阶段按区间读取。gap 合并相邻区域，explain 仅看计划。统计观测区负载，不含头尾和单成员检查 |
| lookup | keys 和 values 建唯一索引。返回索引和选中字段。键不存在时值为 null |
| profile | group_by 分组，统计缺失标签、极值、均值、样本标准差、字符宽度。max_categories 启用频数，超限标记 overflow 并丢弃不完整计数 |
| select | 原始字段投影，写同版本 XPT，返回实际输出行数。对 V5 请另记 scan.emitted |

查询顺序为 first/length 指定原表行窗，where 过滤，skip/limit 选命中序列，columns 决定列序。columns 为空代表所有列。budget 默认 65,536 字节，批次至少容纳一行。稀疏模式按列区间发请求，适用于宽表。仅投影的列和谓词实际访问的字段会被解码，完整性确认请另跑 verify。

```json
{"columns":["SEQN","RIDAGEYR"],"where":["and",["between","RIDAGEYR",20,39],["not",["missing","SEQN"]]],"limit":20}
```

- 等值、大小关系使用 eq、ne、lt、le、gt、ge，形式为 `["ge","id",2]`。字段比较用 `["fields","low","le","high"]`。between 含端点，in 接值数组，prefix 与 contains 作用于字符列。
- 用 and、or、not 嵌套表达式。数字缺失顺序为 `._ < . < .A < … < .Z < 任意有限数`。普通缺失用 null，字母缺失用 `{"missing":"A"}`。字符空串视为缺失，字符串按 MoonBit 字符串比较。值的 JSON 输出采用带标签数组，如 `["Missing","A"]`。
- 行号和数量参数只接受十进制非负整数字面量。数字字面量经 binary64 变换后若改变规范十进制表示就拒绝，绝对值达到 2^53 时使用实际存储的精确整数比较。高精度标识符建议从源端保存成字符列。

## 数字精度与结果解释

- `view` 可加 `{"wire_detail":true}`，每行的 rounded_hex 按字段名列出有舍入的 IBM 原值。Node 24 命令行保留可精确存入 Double 的大整数十进制数字。其他 JSON 读者若自动转浮点仍可能舍入，长编号优先存字符列。
- 表上的数字筛选在浮点数相等时检查原始有效位。字面量代表传入的 binary64。独立 Value.matches 只比较已解码的值，无法复原被舍去的位。
- `profile` 的 rounded_key_hex 和频数项的 rounded_hex 区分预览值相同的分组与类别。integral_count 仍指解为双精度后的整数数目，exact_integral_count 按 IBM 原值判断。均值、极值和标准差仍使用双精度。
- `compare` 对双精度显示不同的数再检查精确容差。超过容差时计入 different_values。rounded_differences 统计解码相同但原数值不等的格数，属于 different_bytes 的子集。纯补宽、正负零不会计入此项。严格验收请检查 identical，不能只看 different_values。

## 版本交付

| 动作 | 入口 |
|---|---|
| plan | V8 普通降版预览，展示别名、标签截短和过长格式的替代。无输出文件 |
| migrate / restore | V8 转 V5 并生成同名 .json 清单。反向命令要求 `--dict 文件.xpt.json` |
| pack / unpack | 同样成对使用。超过 200 字节的文本以分段列承载，普通列保留原有类型。解包需原清单 |
| upgrade | 普通 V5 直接升 V8，按原有短名字典写入，不推断缺失的长名 |
| widths / recode | 先扫描可表示性和实际宽度 / 再写 V8。sizing 取 preserve、grow 或 compact，target_encoding 指定新编码 |

recode 的 edits 数组决定保留列及列序。省略时保留全部字段，指定时可以用字符串选择原列，或用对象修改名称、标签、宽度和格式。不会默认截断。物理宽度变化时需自行评估显示格式是否也要调整。

```json
{"target_encoding":"utf8","sizing":"compact","edits":["shipment_id",{"source":"warehouse","name":"warehouse_name","label":"库房名称","width":48}]}
```

## 按原件验收

`verify-delivery` 只读核验，无需创建恢复件。它要求交付的 V5、JSON 清单和独立保存的原始 V8，自动区分普通和分段清单。需要保存结果时，使用 `restore` 或 `unpack` 并带上 `--against`。这三个命令都使用 MoonBit 核心。下例沿用 README 中的 trial 文件。

```sh
node tools/xpt.mjs verify-delivery trial/legacy.xpt --dict trial/legacy.xpt.json --against trial/current.xpt
node tools/xpt.mjs restore trial/legacy.xpt --dict trial/legacy.xpt.json --against trial/current.xpt --out trial/checked.xpt
```

成功返回 `reference_verified=true`。错表、错字典、错行数、损坏的载荷、任意字段的原始值字节变化均非零退出。观测差异报告原件的绝对字节偏移、行号和字段名，偏移与行号从 0 开始。文件系统时间戳和 XPORT 保留区不参与原件对比。原件默认按清单编码打开。原件缺少声明且尾部有歧义时，只能根据交付记录用 `--options` 显式传原件行数，例如 `{"rows":3}`。不会用待验证清单的行数代替独立证据。

库入口 `Delivery::verify_against(source, reference)` 和 `Delivery::restore_checked_to(source, reference, sink)` 分别接受 V5 Source 和 V8 Table。`execute` 使用相同顺序的两个 Source。普通及分段交付均逐块读，典型块为 64 KiB，单行更宽时按整行处理。额外保留表头、字典、两个数据块及长字段重组空间。写出前预检完整数据，之后再读 V5 写出。两份输入在整个操作期间必须稳定。发生 I/O 故障须丢弃暂存结果。

没有原件时，原有 `restore` 和 `unpack` 仅确认 V5 与清单配对。若两个批次的 V5 字节相同，需另有可信的来源记录或原件才能确认批次。见[对照测试](../src/reference_wbtest.mbt)。

## 合表、修订与对比

先执行 README 的演示。以下两条命令均以 trial/current.xpt 为输入。第二条输出新文件。

```sh
node tools/xpt.mjs preview trial/current.xpt --options "@examples/revision.json"
node tools/xpt.mjs revise trial/current.xpt --options "@examples/revision.json" --out trial/revision.xpt
node tools/xpt.mjs compare trial/current.xpt trial/revision.xpt
```

预期仅第 0 行 shipment_status 从 .A 变为 1。重复对新文件应用相同修订会触发 precondition。update 必须提供每个修改字段的旧值。已有 IBM 数值包含 Double 无法表达的低位时，即使显示值相同，update 和 delete 仍会拒绝该数值的近似旧值。delete 需提供 key 与完整旧行 expected。insert 需传完整 values。批内禁止重复命中、复用删除键或修改键列。顺序是保留行按源序，新增行按请求序。所有编辑都以同一份稳定源为基准。

- append 按不区分大小写的变量名纵向合并。alignment 默认 match，也可取 union 或 intersection。metadata 默认 strict，可显式指定 fill 补空值或 first 采用首个定义。source_column 记录来源，输出为 V8。
- join 需要两个文件及唯一 keys。mode 默认 both，拒绝未匹配键，另有 inner、left、full。设置 right_prefix 处理同名非键列，indicator 写匹配来源。示例 `{"keys":["SEQN"],"mode":"left","indicator":"origin"}`。两侧编码必须一致。
- compare 默认按顺序，设置 keys 则按唯一键。samples 限制差异样本，absolute 与 relative 对普通数值生效，容差内变化仍影响 identical。仅比较同名同类型字段的观测，列新增、删除、改名和类型变化在 schema_changes 单列。different_bytes 是字节内容有差别的单元格数。unmatched 行单计。
- 键索引默认合计 100 万行和 64 MiB 编码后键字节。max_rows、max_key_bytes 可调，Map、对象和索引数组还有额外开销。禁止空键和重复键。复合字符键包含长度，数字采用原 IBM 字节补足八位，避免先经浮点近似合并。

## 对比结果与字节位置

`compare` 默认发现差异也会正常返回。用于自动验收时，可加 `--fail-on-difference`，只对 compare 有效。结果完全一致时退出码为 0，完成对比且 `identical=false` 时为 2，两种情况都输出 JSON。文件无法解析、参数错误等失败返回 1。该选项不放宽容差，也不忽略行序或字典变化。下例在 README 的 trial 目录已准备好后运行。

```sh
node tools/xpt.mjs compare trial/current.xpt trial/back.xpt --fail-on-difference
```

若希望定位原始文件中的字节，另用 `--options` 传 `{"wire_detail":true,"samples":20}`。新增的 `locations` 与 `report.samples` 按位置一一对应。`within_cell` 是该格的首个不同字节下标，`left_offset`、`right_offset` 是文件绝对偏移，均从 0 开始。`left_byte`、`right_byte` 给出十进制字节。短侧字段若已结束，该侧没有偏移和值，不能把下一列算入。行缺失、两侧原始字节相同而解码值不同的情况返回空位置。字典差异仍在 `schema_changes`，纯行序变化见 `moved_rows`。只记录样本上限以内的位置，未取样的格仍参与计数。库入口为 `compare_with_offsets`，定位过程复用已经读取的行。

绝对容差和相对容差按 API 的 binary64 参数取值。对显示值不同的两个数，使用未舍入的 IBM 值计算绝对差。满足绝对差不超过 absolute，或绝对差不超过 relative 乘两者绝对值的较大值，才计入 `within_tolerance`。显示值相同但 IBM 原值不同的情况仍计入 `rounded_differences`。特殊缺失码不使用容差。任何字节差异均会让 `identical` 为假。

## CSV 交接

UTF-8 文件起始签名会被识别并跳过。若表头本身以 U+FEFF 开头，导出时对它加引号，以免重新导入时被当作签名。选项文件与清单须为有效 UTF-8，遇到损坏的字节序列会拒绝执行。

`preflight` 和 `import` 读有表头 CSV。schema 传 inspect 的 schema 或 [简化定义](../examples/import.json)。顶层 encoding 指 CSV 编码，schema.encoding 指 XPT 编码。delimiter 取逗号、制表符或分号。支持 UTF-8 BOM、转义双引号、跨块带引号换行以及 LF 和 CRLF。拒绝重复列、缺列、残缺引号及多余字段。blank_missing 和 trim_end 默认关闭，可显式开启空数字转普通缺失、字符尾空格规范化。浮点文本按 binary64 解析，CSV 不能替代高精度十进制数据库。

`csv-audit` 先检查每个选中字段格式化、解析、重新编码后是否仍具有相同字节。导出 `csv` 使用 UTF-8 和 CRLF，`{"exact":true}` 要求检查通过并返回对应 schema。导回时把 schema 放到 import 选项并留足 max_record，默认 16 MiB，最多 64 MiB。普通 csv 可用 labels 作为表头，可能不唯一。打开来源不明的 CSV 时用纯文本解析，工具不会更改看似公式的字段。

## 库调用约定

生产 API 见 [接口清单](../src/pkg.generated.mbti)。Source::new 必须读满指定字节并保持内容不变。自定义 sink 收到错误时须丢弃所有已写部分。库内低层 Dictionary.bind 与 restore 只核验逻辑结构和行数，允许有意改值。只有已从外部确认单成员时才可传 single_dataset=true。需要核对同一份交付文件时使用 Table.deliver 和 Delivery.parse / restore_to，与命令行一致。
