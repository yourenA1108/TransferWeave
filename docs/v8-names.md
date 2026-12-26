# V8 含空格字段的实测与复现

最小用例是 `schema("D", [numeric("a b")])`。在 0.3.1，计算行宽就会因名称校验而失败。0.3.2 在 V8 保留原名，降到 V5 时分配合法短名，恢复时还原名字、大小写、列序和每个观测值的字节。

## 复现方法

在项目根目录执行任一项。下面测试不需要商业 SAS 许可证。

- 运行 `moon test src/variable_names_wbtest.mbt --target js`，覆盖 8 个有正反例的测试。
- 运行 `python tools/build_lab.py`，打开 `work/TransferWeave.html`，点击「含空格列名」。对应[字段定义](../examples/names.json)和[原始 CSV](../examples/names.csv)共 7 列、3 行。界面应报告四个差异计数均为 0。下载 V5 和 JSON 后重新一起打开，再检验原列名。点击模拟改动时应拒绝恢复。
- 下面的命令可直接生成文件。为保护原件，输出文件必须尚不存在。使用主工具链、Node 24，工作路径可含中文。

```sh
moon build --target js --release --deny-warn
node tools/xpt.mjs import examples/names.csv --options "@examples/names.json" --out names8.xpt
node tools/xpt.mjs migrate names8.xpt --out names5.xpt
node tools/xpt.mjs restore names5.xpt --dict names5.xpt.json --out back8.xpt
node tools/xpt.mjs compare names8.xpt back8.xpt
```

| V8 输入 | V5 交付 | V8 恢复 | 检查要点 |
|---|---|---|---|
| `a b` | `A_B1` | `a b` | 原有短名优先，第一列首值 15 |
| `a_b` | `A_B` | `a_b` | 保留合法短名，首值 1001 |
| `a-b` | `A_B2` | `a-b` | 不覆盖前两列，保留 .A 与 ._ |
| `a  b` | `A__B` | `a  b` | 中间有两个空格 |
| ` 仓库名` | `V0000005` | ` 仓库名` | 开头有一个空格，行值为南京、广州和成都 |
| `3 %` | `V3__` | `3 %` | 数字开头 |
| `net,kg` | `NET_KG` | `net,kg` | CSV 表头有引号 |

比较结果必须为 `identical=true`。仅当使用本库同版本的规范写入示例时，额外要求 V8 整文件相同。外部文件的时间戳和保留字段可能重新生成。

## 对应规则与独立证据

[SAS VALIDVARNAME=ANY](https://support.sas.com/documentation/cdl/en/lrdict/64316/HTML/default/a000279245.htm) 允许内嵌空格及多字节字符，名称最多 32 字节，前导空格保留，忽略尾部空格，禁止空名、全空格和 NUL。库接口传原始名称 `a b`。SAS 代码则使用 `options validvarname=any;` 和名称字面量 `'a b'n`。V5 短名、数据集名、格式名另有约束。详见[设计说明](design.md)。

| 证据 | 检查范围 |
|---|---|
| [MoonBit 测试](../src/variable_names_wbtest.mbt) | 编码长度 32/33、UTF-8 跨第八字节、四种编码、LABELV8/V9、非法输入、碰撞、分段、筛选、追加及 CSV |
| [独立读写器](../tools/oracle.py) 的 extended_names | pyreadstat 1.3.8 的写入接口拒绝空格。先用 ReadStat 写表，再由独立 Python 测试按公开布局仅替换两处 NAMESTR 名称槽。ReadStat 读入该合成 V8、本库生成的 V5 和恢复 V8，核对 11 列、33 个值。命令为 `python tools/oracle.py` |
| [浏览器测试](../tools/browser_test.py)和[下游安装测试](../tools/consumer.py) | 检查实际下载、重读、安装及 API 调用，任一列名被折叠或别名对应错误即失败 |
| [授权 SAS 批处理](sas.md) | 另备带空格、下划线、连字符的同表双向试验。准备文件和外部读者通过不代表 SAS 进程通过 |

这些证据中，含空格的独立样例为合成文件。原生 SAS 表对照是另一组数据，不能据此宣称已在商业 SAS 中验证任意扩展名。
