# TransferWeave 0.4.0 验收对照

用同一张表检查从 V8 生成 V5、把旧格式交给下游，再用原始清单恢复 V8 的完整路径。项目处理单成员 SAS XPORT，输入为原始 XPT 或按声明字段导入的 CSV。范围与失败条件见[五项工程承诺](commitments.md)。

## 最短复现

在仓库根目录用 moonc 1.0.0-rc3+59b6157b9 运行。下面的演示和单元测试不依赖 SAS。JS 后端需要 Node.js 24。

```sh
moon version --all
moon check --target js,wasm,wasm-gc --deny-warn
moon build --release --target js,wasm,wasm-gc --deny-warn
moon test --target js,wasm,wasm-gc --deny-warn
moon run src/demo --deny-warn
```

三个后端各 95 项测试。第二个示例验证 `a b`、`a_b`、`a-b` 三个不同的 V8 列名，其中 `a_b` 优先保留合法短名。生成 `A_B1`、`A_B`、`A_B2` 后，用 V5 和字典恢复这张表。别名错误或恢复字节不符都将非零退出。整文件相同的预期仅适用于这个受控样例，外部生产者的保留区、标识与时间戳可能不同。

| 验收项 | 证据与复跑入口 |
|---|---|
| 1. 实现语言和工具链 | [MoonBit 源码](../src)实现布局解析、IBM 浮点、迁移、恢复、查询与合表。[CI](../.github/workflows/check.yml) 两个任务都安装并校验同一 RC3 版本。 |
| 2. 公开仓库及提交 | [仓库](https://github.com/yourenA1108/TransferWeave) · [提交记录](https://github.com/yourenA1108/TransferWeave/commits/main/) · [版本变化](../CHANGELOG.md) |
| 3. 源码与核心功能 | [设计](design.md) · [公开接口](../src/pkg.generated.mbti) · [承诺及反例](commitments.md)。Node 宿主处理文件和命令行，转换由 MoonBit 完成。 |
| 4. 使用说明 | [安装、库调用、文件迁移和恢复](../README.md) · [参数及错误处理](usage.md) |
| 5. 持续集成 | [自动化运行记录](https://github.com/yourenA1108/TransferWeave/actions/workflows/check.yml)。check 执行格式、检查、构建、测试、示例和外部验证。downstream 检查发布包内容并运行独立工程。 |
| 6. 最小示例 | [可直接运行的演示](../src/demo/main.mbt) · [带空格的七列输入](../examples/names.csv) · [离线演示复现](lab.md) |
| 7. 核心路径测试 | [复验记录](verification.md) · [名称边界](v8-names.md) · [生态互操作](research.md)。如将样本配上另一批清单，即使 V5 字节相同，提供原件后仍必须拦截。 |
| 8. 公开包 | [Mooncakes 0.4.0](https://mooncakes.io/docs/yourenA1108/transferweave@0.4.0)。用 Python 3.13 执行 `python tools/consumer.py --registry`，从新工程下载并核对源码，再从三个后端调用公开 API。 |
| 9. 许可证与来源 | [MIT](../LICENSE) · [规范、依赖与测试资料](../NOTICE.md)。独立实现，无外部 XPORT 引擎运行依赖。 |

## 如何判断验证范围

- `python tools/recheck.py` 复核本地安装包。先执行 `python -m pip install -r requirements-dev.txt` 再运行 `python tools/recheck.py --nhanes`，额外对照 CDC 公开表。独立左连接核对 610,764 格，扩宽并调整列序后的追加核对 444,192 格。
- [SAS 兼容性](sas.md)区分第三方写入、真实 SAS 参考文件和授权 SAS 实机读回。原生表与 XPT 共对照 206 个值及 16 个字段描述。真实 SAS 进程对本项目输出的双向测试仍未运行，输入准备步骤不会产生通过凭证。
- 原始清单绑定交付件，CRC 只检查意外变化。清单不可替代 V8 原件进行批次核验。本库不解析 SAS7BDAT、CPORT 或多成员归档。
