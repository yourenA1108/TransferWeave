# 离线页与命令行互验

## 用原始 V8 核对收到的交付物

打开本地文件，依次选交付 V5、配套 JSON 和原始 V8。第三项在选中 JSON 后出现。此时用收到的 V5 和字典直接恢复，和另选的原件比较。若原件行数有歧义，按原件的交接记录填写。核对通过后显示「与原件一致」。如果拿错批次，即使 V5 与清单彼此匹配，表名、标签、列序、行数或任一观测字节变化都会阻止下载。整份数据都参与检查，包括预览之外的行和列。

若没有提供原件，页面会明确提醒，只能验证清单配对和从恢复表开始的新一轮迁移。校验值无法认证来源。可用[独立写入的六列文件](v8-names.md)复现。

## 比较含空格字段名

点击「含空格列名」，比较前三列的映射。第一列和第四列分别含一个和两个空格，第五列名称开头有一个空格。浏览器须保留这些区别。下载与复现步骤见[七列示例](v8-names.md)。点击「长名冲突」回到初始示例。

## 先用示例辨认一次字段冲突

在交付目录打开 `TransferWeave.html`。源码包使用 `python tools/build_lab.py` 从当前模块和 MoonBit core 生成 `work/TransferWeave.html`。无需本地服务器。生成页面时将编译器产物导出的 run 绑定到同一段 Worker 脚本，兼容直接从磁盘打开的页面。源文件位于 [tools/lab](../tools/lab/index.html)，请勿单独打开模板文件。

1. 页面从仓库的 [输入](../examples/input.csv) 与[字段定义](../examples/import.json) 现场生成 V8。点击交付 V5。两列分别为 SHIPMENT 和 SHIPMEN1。只要其中一列被覆盖，往返对比就应失败。
2. 点击第 1 行 .A，再点击第 3 行 ._。两个首字节应分别显示 41、5F。切换三个预览，核对当前单元格的三份字节。列宽超过 16 字节时只展示前缀，完整比较仍使用全宽。页面偏移从 0 开始，行号从 1 开始。CLI 和库的行号从 0 开始。
3. 点“模拟改动 1 字节”。页面把副本送入 Worker，修改观测区首字节再用原清单恢复。空表没有观测区，会修改末字节。应看到 `file CRC differs`，下载仍给出原文件。
4. 点击保存区的四个链接，得到起始表、交付表、配套清单与恢复表。把前三份放在空目录 trial 中，从工程根目录执行以下命令。重名文件需先移动到另一个目录。

```sh
moon build --release --target js --deny-warn
node tools/xpt.mjs restore trial/Shipments.legacy.xpt --dict trial/Shipments.legacy.xpt.json --out trial/cli.xpt
node tools/xpt.mjs compare trial/Shipments.source.xpt trial/cli.xpt
```

预期 identical 为 true。界面“往返一致”只说明当前起始 V8 的逻辑字典、行序和观测数据，与本轮恢复的 V8 一致。系统标识、时间和填充可变。配套清单用于检测错配，不能证明发件人身份或原数据成立。

## 再换一份输入

- 单独打开 V8 会直接验证。单独打开 V5 会先按现有短名升版，再以升版结果为起点。尾部空白有歧义时，页面拒绝猜测。根据交付记录补填行数，重新打开。
- 只提供 V5 和本工具生成的清单，先验证并还原，再以还原出的 V8 重新导出和对比。此模式无法证明未提供的历史源文件与还原结果一致。若有原 V8，可使用上面的三文件核验或 CLI compare。
- 宽文本会自动转为多个带长度前缀的承载列。命令行要用 unpack 恢复该类清单。V5 可以单独查看每段，数据使用方需要清单才能拼回原列。
- 默认 UTF-8，另可选 ASCII、Latin-1 和 Windows-1252，提供清单时采用清单编码。表格最多预览 8 行和 32 列，长文本仅显示前 100 个 UTF-16 单元，数值预览采用双精度。出现 ≈ 表示该值有舍入，点击查看完整数值字节。
- 文件上限为每份 16 MiB，输入表与分段后交付表最多 256 列。浏览器会在内存中保留多份副本。更大的文件使用命令行或 Source 定位读取。数据在本地处理，保存的文件由浏览器管理。

## 自动复测

```sh
python -m pip install playwright==1.60.0
python tools/build_lab.py
python tools/browser_test.py --browser "C:/Program Files/Google/Chrome/Application/chrome.exe"
```

可替换为本机 Edge 路径，或先用 Playwright 安装 Chromium 再省略 --browser。另可指定 --cdc 加上已由 oracle.py 核对摘要的 DEMO_J.xpt 路径。脚本使用离线浏览器上下文，记录页面错误和 HTTP(S) 请求，检查 390 像素宽布局、下载、字节显示、配对、错配、尾部歧义、分段回读及 Node 互验。未验证移动设备或非 Chromium 浏览器。
