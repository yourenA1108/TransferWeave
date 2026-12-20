# TransferWeave

用 MoonBit 在 SAS XPORT V8 和 V5 之间迁移**单张统计数据表**。把 V8 长字段名映射成互不冲突的 V5 短名，用配套 JSON 保留原字典。接收方可用旧工具读 V5，交回原文件时可恢复 V8，并逐字段检查字典和观测字节。

最小反例是两列 `shipment_id` 和 `shipment_status`。直接截到八个字符都会得到 `shipment`。例子中它们变成 `SHIPMENT` 和 `SHIPMEN1`。普通缺失、`.A`、`._` 以及双精度不能精确表示的 IBM 小数都沿原始字节传输。迁移保持已建模的字典和行数据，文件创建时间、系统标识、保留区和填充会重新生成。

[使用手册](docs/usage.md) · [格式、算法与边界](docs/design.md) · [同输入生态对照](docs/research.md) · [验证记录](docs/verification.md) · [来源与许可](NOTICE.md)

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

- `node tools/stress.mjs` 比较普通与稀疏读取的实际字节数，运行 2,500 次确定性变异。
- `python tools/lines.py` 分文件统计 MoonBit 实现。统计排除测试、示例、空行、注释、接口文件及嵌入的 JS 表达式。
- Python 3.13 的独立验证环境安装 `python -m pip install -r requirements-dev.txt`，执行 `python tools/oracle.py`。增加 `--nhanes` 会按需下载两份 CDC 公共数据到 work 并核对摘要。请先阅读 [数据使用说明](NOTICE.md)。
- 所有命令与预期见 [复验记录](docs/verification.md)。[申报承诺与验收表](docs/commitments.md) 记录本地证据。

## 适用边界

不读取 SAS7BDAT、CPORT、压缩数据、多成员归档或外部格式目录。编码需明确，默认 UTF-8。接受的命名和列宽是限定子集。V5 未记录行数且尾部可解释成多种行数时，请先用 `inspect` 并从交付清单取得准确行数。无法仅靠文件本身发现所有整行丢失。每个文件小于 2 GiB。适合单机统计数据交换。

MIT 许可。现有生态已有 V5 读写，项目的核心贡献是 V8 扩展记录、可恢复的跨版本交付和原始字节核对。
