# TransferWeave

用 MoonBit 在 SAS XPORT V8 和 V5 之间迁移**单张统计数据表**。把 V8 长字段名映射成互不冲突的 V5 短名，用配套 JSON 保留原字典。接收方可用旧工具读 V5，交回原文件时可恢复 V8，并逐字段检查字典和观测字节。

最小反例是两列 `shipment_id` 和 `shipment_status`。直接截到八个字符都会得到 `shipment`。例子中它们变成 `SHIPMENT` 和 `SHIPMEN1`。普通缺失、`.A`、`._` 以及双精度不能精确表示的 IBM 小数都沿原始字节传输。迁移保持已建模的字典和行数据，文件创建时间、系统标识、保留区和填充会重新生成。

[使用手册](docs/usage.md) · [格式、算法与边界](docs/design.md) · [同输入生态对照](docs/research.md) · [验证记录](docs/verification.md) · [来源与许可](NOTICE.md)

若两个 IBM 数值只差一个低位，转为 Double 后可能都显示为 15。0.3.0 的筛选、分组和频数仍能区分它们。离线预览标出舍入，命令行使用 `view` 的 `{"wire_detail":true}` 可查看相应字段的原始十六进制。比较报告用 `rounded_differences` 单列这类变化。

## SAS 兼容性

0.3.1 使用有上游 SAS 导出记录的 V8 文件与原生表交叉验证，并按 SAS 论文示例逐字节检查 V5、V8、LABELV9 写出。安装验证依赖后执行 `python tools/sas_reference.py`。本机尚无授权 SAS 运行结果。请查看[证据、限制和双向实测入口](docs/sas.md)。

## 在浏览器里验证

交付目录中的 `TransferWeave.html` 可以直接用 Chrome 或 Edge 打开，无需起服务器。示例会真实生成长字段名冲突的 V8，导出 V5 后用清单恢复，并比较字典与全部观测。点选 `._` 可查看三次读数的原始字节，再点“模拟改动 1 字节”，确认引擎会拒绝恢复损坏的副本。可以换用自己的单表，或选择 V5 加配套 JSON。详见[离线页说明](docs/lab.md)。

从源代码生成相同页面需要 Python 3.13 和主工具链。运行 `python tools/build_lab.py`，双击 `work/TransferWeave.html`。页面在本地运行编译后的 MoonBit 模块，不连接远程服务。

## 三分钟验证

已测主工具链为 moonc `0.10.17+093cb8f9c`。库只用 MoonBit core。命令行需 Node.js 24。所有命令从仓库根目录运行。Windows PowerShell 和 Bash 均可逐行执行。

```sh
moon version --all
moon check --deny-warn
moon build --release --target js --deny-warn
moon test --deny-warn
moon run src/demo
```

示例应打印 `rows: 2, identical: true`，随后输出包含 `.A` 和南京的记录。使用真实文件入口时，先建一个空输出目录。命令拒绝覆盖已有文件，重复演示请换目录名。

```sh
mkdir trial
node tools/xpt.mjs import examples/input.csv --options "@examples/import.json" --out trial/current.xpt
node tools/xpt.mjs migrate trial/current.xpt --out trial/legacy.xpt
node tools/xpt.mjs restore trial/legacy.xpt --dict trial/legacy.xpt.json --out trial/back.xpt
node tools/xpt.mjs compare trial/current.xpt trial/back.xpt
node tools/xpt.mjs view trial/back.xpt --options "@examples/filter.json"
```

对比应返回 `identical=true`。最后一条应保留第 0、2 行的 `.A` 和 `._`。配套的 `.json` 是字典与校验信息，交接时必须与 V5 文件一起保存。若旧工具改写了文件，严格恢复会拒绝。需要在原始 V8 上修订时可使用 `preview` 和 `revise`。

## 嵌入 MoonBit

本地模块名暂为 `local/transferweave`，尚未上架。完整示例在 [src/demo](src/demo/main.mbt)。在自己的 moon.pkg 中导入 `"local/transferweave" @x`，用 moon.work 引用解压后的项目。可用 `moon package` 和 `python tools/consumer.py` 验证独立下游。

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
- 所有命令与预期见 [复验记录](docs/verification.md)。[申报承诺与验收表](docs/commitments.md) 记录本地证据。

## 适用边界

不读取 SAS7BDAT、CPORT、压缩数据、多成员归档或外部格式目录。编码需明确，默认 UTF-8。接受的命名和列宽是限定子集。V5 未记录行数且尾部可解释成多种行数时，请先用 `inspect` 并从交付清单取得准确行数。无法仅靠文件本身发现所有整行丢失。每个文件小于 2 GiB。适合单机统计数据交换。

MIT 许可。现有生态已有 V5 读写，项目的核心贡献是 V8 扩展记录、可恢复的跨版本交付和原始字节核对。
