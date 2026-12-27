# TransferWeave

用 MoonBit 在 SAS XPORT V8 和 V5 之间迁移**单张统计数据表**。把 V8 长字段名映射成互不冲突的 V5 短名，用配套 JSON 保留原字典。接收方可用旧工具读 V5，交回原文件时可恢复 V8，并逐字段检查字典和观测字节。

最小反例是两列 `shipment_id` 和 `shipment_status`。直接截到八个字符都会得到 `shipment`。例子中它们变成 `SHIPMENT` 和 `SHIPMEN1`。普通缺失、`.A`、`._` 以及双精度不能精确表示的 IBM 小数都沿原始字节传输。迁移保持已建模的字典和行数据，文件创建时间、系统标识、保留区和填充会重新生成。

[使用手册](docs/usage.md) · [格式、算法与边界](docs/design.md) · [同输入生态对照](docs/research.md) · [验证记录](docs/verification.md) · [来源与许可](NOTICE.md)

[Mooncakes 0.4.0](https://mooncakes.io/docs/yourenA1108/transferweave@0.4.0) · [RC3 持续集成与离线演示下载](https://github.com/yourenA1108/TransferWeave/actions/workflows/check.yml) · [五项验收表](docs/commitments.md)

**快速复现**　使用 moonc `1.0.0-rc3+59b6157b9` 在项目根目录执行 `moon run src/demo --deny-warn`。示例在内存中生成两张表，检查普通交付和含空格列名的往返结果。若真实恢复值或别名不一致，示例会失败。详见[验证步骤](#三分钟验证)、[安装和库示例](#嵌入-moonbit)及[九项验收对照](docs/acceptance.md)。

## 两份 V5 一模一样，清单却拿错了

假设 `Trial Visit A` 与 `Trial Visit B` 只有表名不同。迁移后两张表都叫 `TRIAL_VI`，V5 文件可以逐字节相同。两份清单各自有效，单靠文件校验无法判断应该还原哪一张。点击离线页的「模拟拿错清单」可复现。保留原始 V8 时，使用 [verify-delivery 或带 --against 的恢复](docs/usage.md#按原件验收)逐块核对字典和全部观测字节。发现差异立即退出，核验通过前不调用输出回调。

## 直接验证带空格的 V8 字段名

0.4.0 支持 `a b`、`a_b`、`a-b` 同表共存，分配的 V5 短名依次是 `A_B1`、`A_B`、`A_B2`。恢复时逐列还原原名、标签和观测值。运行 `moon test src/variable_names_wbtest.mbt --target js`，或在离线页点击「含空格列名」。[查看七列样例、命令和独立读回结果](docs/v8-names.md)。

0.4.0 同时支持 V8 扩展表名。选择交付 V5、配套 JSON 和原始 V8 后，离线页直接比较原件与实际恢复件。即使清单和 V5 配套，拿错批次时也会停止下载。[第三方写入的六列样本](docs/v8-names.md#独立写入再交给另一套软件读取)由 Python xport 生成，ReadStat 分别读回三个阶段的文件。

## 自动验收和差异定位

0.4.0 支持 [compare 的严格退出码和字节定位](docs/usage.md#对比结果与字节位置)。开启 `--fail-on-difference` 后，发现差异返回 2。启用 `wire_detail` 可定位到两个文件中首个不同字节，即使长文本前 64 字节完全相同。数值容差对 IBM 原始精度求差，顺序对比与连续的键匹配按块读取。见[独立验证和读请求计数](docs/verification.md)。

## 与已有 XPORT 读者的分工

如果任务仅需读取 V5，已有 MoonBit 工具可以完成。这里处理的是交付给旧系统之后，怎样恢复原始 V8 字典，并证明哪些内容发生了变化。

| 用同一批数据验证 | MoonFrame 0.10.0 的 XPORT 入口 | MoonXPT 0.1.0 的 read_library 与 Reader | TransferWeave 0.4.0 |
|---|---|---|---|
| V5 对照文件 | 接受 | 接受 | 接受 |
| V8 同前缀长名、长标签与日期格式 | 拒绝 LIBV8 | 拒绝该版本 | 读入，生成 V5 和配套清单，再恢复 V8 |
| 用本库降版的出货表 | 读回三行和中文，两个缺失码显示为 null | 使用 Reader 和 3 行提示，保留 .A 和 ._，文本按原始字节核对 | 原始 V5 配合 JSON 复原 V8，改动一个字符后拒绝恢复 |
| 直接输入 V8 时的结果 | 在读入前停止 | 在读入前停止 | 比较列名、标签、格式、行序及原始观测字节，误配清单拒绝恢复 |

结论限于[所列固定版本和调用入口](docs/research.md)。对照用 ReadStat 生成两份文件，实验入口为 [competitors.py](tools/competitors.py)。将 V5 交给已有工具使用，保留 JSON 与未经改写的 V5 才能严格恢复。单独一份 V5 无法推断丢失的长名。

若两个 IBM 数值只差一个低位，转为 Double 后可能都显示为 15。本库的筛选、分组和频数仍能区分它们。离线预览标出舍入，命令行使用 `view` 的 `{"wire_detail":true}` 可查看相应字段的原始十六进制。比较报告用 `rounded_differences` 单列这类变化。

## SAS 兼容性

0.4.0 使用有上游 SAS 导出记录的 V8 文件与原生表交叉验证，并按 SAS 论文示例逐字节检查 V5、V8、LABELV9 写出。安装验证依赖后执行 `python tools/sas_reference.py`。本机尚无授权 SAS 运行结果。请查看[证据、限制和双向实测入口](docs/sas.md)。

## 在浏览器里验证

生成的 `work/TransferWeave.html` 可以直接用 Chrome 或 Edge 打开，无需起服务器。示例会真实生成长字段名冲突的 V8，导出 V5 后用清单恢复，并比较字典与全部观测。点选 `._` 可查看三次读数的原始字节，再点“模拟改动 1 字节”，确认引擎会拒绝恢复损坏的副本。可以换用自己的单表，或选择 V5 加配套 JSON。详见[离线页说明](docs/lab.md)。

从源代码生成相同页面需要 Python 3.13 和主工具链。运行 `python tools/build_lab.py`，双击 `work/TransferWeave.html`。页面在本地运行编译后的 MoonBit 模块，不连接远程服务。

## 三分钟验证

本版验收工具链为 moonc `1.0.0-rc3+59b6157b9`。库只用 MoonBit core。命令行需 Node.js 24。所有命令从仓库根目录运行。Windows PowerShell 和 Bash 均可逐行执行。

使用 Python 3.13 执行 `python tools/recheck.py`，依次核对格式、接口、三个后端和独立下游项目。主源码直接启用严格检查。以下为最短复现步骤。更多测试见[验证记录](docs/verification.md)。

```sh
moon version --all
moon check --deny-warn
moon build --release --target js --deny-warn
moon test --target js,wasm-gc,wasm --deny-warn
moon run src/demo --deny-warn
```

示例应打印 `rows: 2, identical: true`，随后输出包含 `.A` 和南京的记录，以及 `a b, a_b, a-b -> A_B1, A_B, A_B2 -> V8 bytes identical`。使用真实文件入口时，先建一个空输出目录。命令拒绝覆盖已有文件，重复演示请换目录名。

```sh
mkdir trial
node tools/xpt.mjs import examples/input.csv --options "@examples/import.json" --out trial/current.xpt
node tools/xpt.mjs migrate trial/current.xpt --out trial/legacy.xpt
node tools/xpt.mjs verify-delivery trial/legacy.xpt --dict trial/legacy.xpt.json --against trial/current.xpt
node tools/xpt.mjs restore trial/legacy.xpt --dict trial/legacy.xpt.json --against trial/current.xpt --out trial/back.xpt
node tools/xpt.mjs compare trial/current.xpt trial/back.xpt
node tools/xpt.mjs view trial/back.xpt --options "@examples/filter.json"
```

对比应返回 `identical=true`。最后一条应保留第 0、2 行的 `.A` 和 `._`。配套的 `.json` 是字典与校验信息，交接时必须与 V5 文件一起保存。若旧工具改写了文件，严格恢复会拒绝。需要在原始 V8 上修订时可使用 `preview` 和 `revise`。

## 嵌入 MoonBit

执行 `python tools/consumer.py --registry` 可在全新项目中从 Mooncakes 安装 0.4.0，逐一核对源码、清单、接口和许可证，在 JS、Wasm GC 和 Wasm 下调用迁移、恢复、对比、稀疏读取、CSV 导入和转码。仅验证本地包时执行 `moon package` 和 `python tools/consumer.py`。

在现有 MoonBit 工程中安装并在目标包的 `moon.pkg` 导入。完整示例见 [src/demo](src/demo/main.mbt)。源码开发时可用 moon.work 指向本仓库，验证正式安装时请在独立目录执行。

```sh
moon update
moon add yourenA1108/transferweave@0.4.0
```

```moonbit
import {
  "yourenA1108/transferweave" @x,
}
```

```moonbit
fn select_pending(bytes : Bytes) -> Bytes raise @x.Fault {
  let table = @x.open_table(bytes)
  let q = @x.query(
    columns=["shipment_id", "warehouse"],
    filter=IsMissing("shipment_status"),
  )
  table.project(q)
}
```

大文件用 `Source::new` 提供按位置读字节的函数，`inspect_source` 查看行数区间，`bind` 绑定行数。库可在 JS、Wasm、Wasm GC 运行。Node 文件宿主只负责定位读、暂存写和命令参数传递。生产路径无需 Python、SAS 或 ReadStat。

## 可复现验证

- `python tools/recheck.py` 逐个执行三个后端的严格检查、构建、测试、示例，检查接口差异、运行压力实验、构建离线页和本地包，再运行隔离下游。需要 Python、MoonBit 与 Node，无需安装 Python 第三方包。源码 ZIP 请解压到独立目录。主工具链在上级 Git 仓库忽略的目录中可能生成空包，复验脚本会检查并拒绝空包、漏文件或内容不符的包。
- `node tools/stress.mjs` 比较普通与稀疏读取的实际字节数，运行 2,500 次确定性变异。
- `python tools/lines.py` 分文件统计 MoonBit 实现。统计排除测试、示例、空行、注释、接口文件及嵌入的 JS 表达式。
- Python 3.13 的独立验证环境安装 `python -m pip install -r requirements-dev.txt`，执行 `python tools/oracle.py`。增加 `--nhanes` 会按需下载两份 CDC 公共数据到 work 并核对摘要。请先阅读 [数据使用说明](NOTICE.md)。
- `python tools/recheck.py --nhanes` 在本地检查基础上增加独立读写、11 个上游样本及两份真实调查表，需先安装验证依赖。无需 CDC 数据时可用 `--external`。复用已核对的输入可指定 `--cache 路径`。
- 所有命令与预期见 [复验记录](docs/verification.md)。[工程承诺与验收表](docs/commitments.md) 记录本地证据。

## 适用边界

不读取 SAS7BDAT、CPORT、压缩数据、多成员归档或外部格式目录。编码需明确，默认 UTF-8。V8 名称按选定编码限制为 1 至 32 字节，支持内部和前导空格，尾随空格按格式填充处理。V5 使用短标识符。V5 未记录行数且尾部可解释成多种行数时，请先用 `inspect` 并从交付清单取得准确行数。无法仅靠文件本身发现所有整行丢失。每个文件小于 2 GiB。适合单机统计数据交换。

MIT 许可。现有生态已有 V5 读写，项目的核心贡献是 V8 扩展记录、可恢复的跨版本交付和原始字节核对。

## 维护与来源

由 [yourenA1108](https://github.com/yourenA1108) 单人维护。项目参考 SAS 公开记录布局独立实现，使用 AI 辅助开发。外部项目仅供技术调研或互操作性验证，具体分工和许可见 [NOTICE](NOTICE.md)。
