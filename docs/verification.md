# 复验记录

## 结论

本地 0.1.0 的实现基线为 `f0cce024a502cc5c64317918089ee6b809acba85`。2026-12-21 在 Windows x64 用 git clone --no-local 创建全新副本，检查工作树为空，再运行以下命令。可追踪输出保存在 [clean-run.txt](clean-run.txt)，已替换本机用户路径并节选长 JSON。后续证据归档提交只增加说明、日志及验收记录。以最终交接目录中的复验日志为准。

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
```

另逐次将上述 js 目标替换为 wasm-gc 和 wasm。全部通过，各 55 个测试。接口基准取默认后端，bridge 仅为 Node 提供 JS 导出。tools/consumer.py 将 moon package 实际产物解压，在临时 moon.work 中仅声明解压包和另一个独立模块，经 JS 与 Wasm GC 调用读写、筛选、迁移、恢复、合表和对比。此处验证的是本地包，不是远程依赖解析。

## 关键结果

- 入口 `tools/oracle.py` 使用 pyreadstat 1.3.8 写独立 V5、V8 与 LABELV9 样本，检查长名冲突、DATE9. 和 LONGLONGFMT10.2、标签及反向可读性。1,025 × 5 个数值与缺失位置逐格等于 ReadStat 的结果。V5 的 3 行短表不提供行数时按预期拒绝，行数提示 1 被拒绝，提示 3 可读。
- [CDC DEMO_J](https://wwwn.cdc.gov/nchs/data/nhanes/public/2017/datafiles/DEMO_J.htm) 为 9,254 × 46，[BMX_J](https://wwwn.cdc.gov/nchs/data/nhanes/public/2017/datafiles/BMX_J.htm) 为 8,704 × 21。两表按 SEQN 左联，匹配 8,704 行，仅左侧 550 行，右侧无余行。独立 ReadStat 读入并用 pandas merge 建参照，逐格核对 610,764 个原始值和 9,254 个来源标记。合表再做 V8 → V5 → V8 后字典和全部观测字节相等。
- pandas 3.1.0 的独立 read_sas 对 DEMO_J 的 18,308 个八字节全零字段读出 2 的负 260 次方。工具验证每一处的文件偏移、原字节均为零及 ReadStat 返回 0，保留差异，以文件编码、手算零值和 ReadStat 为依据。未放宽整表对比的精度。分组均值及样本标准差另按相对容差 1e-12 检查。
- `tools/stress.mjs` 在内存中构造 5,000 行、每行 4,112 字节的单表，共 20,561,200 字节。扫描末 200 行，对 flag=2 的 66 行只返回 id。记录宿主 read 调用字节总和，普通方式 823,680，稀疏方式 3,408，结果逐项一致。两者均含目录读取，观测区分别为 822,400 与 2,128。另跑全表 verify，最大单次读取 61,680 字节。该数字不代表峰值内存或一般查询速度。
- 在固定小文件上用确定性种子做 2,500 次字节变异，1,809 次得到受控错误，没有越界请求或运行时崩溃。其余变异可能落在保留区或产生另一个合法值，不能据此声称能检测一切损坏。
- 统计工具只看 src 的 .mbt 实现，排除 demo、常规与白盒测试、空行、注释和三行内嵌 JS 表达式。共 6,187 行，进一步去除只含标点的行后为 5,038。测试、文档、自动生成接口、Python 和 Node 宿主均未充当规模依据。

## 尚未验证或已知限制

- 独立候选工具链 1.0.0-rc2+ca74ebe6d 可跑 JS 和 Wasm GC 的非严格测试，旧 derive、Buffer 和 JSON API 有弃用警告；该版严格模式未通过，CI 固定主版本。Windows Native 缺 MSVC 与 Windows SDK，无法构建。项目不承诺该后端。
- 本地复跑可复用有固定摘要的两份公共输入和现成的 Python 环境。全新机器下载取决于 CDC、PyPI、GitHub 和工具链服务可用性。未运行 GitHub 托管 CI，未测试商业 SAS、真实外部 V8 用户环境或 Mooncakes 安装。
- 本期正式截止时间、身份和公开仓库待核。未获批的技术目标未被当作官方承诺。
