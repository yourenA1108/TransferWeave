# 来源、许可与分发范围

本仓库以根目录 [MIT](LICENSE) 授权。许可证文本参照 [OSI MIT](https://opensource.org/license/mit)。本项目由 AI 辅助设计、生成代码、测试、审阅和撰写技术文档。项目维护者在公开或申报前需自行理解实现、审核来源、确认身份及贡献关系。技术文档不可当作本人亲写的申报书提交。

| 材料 | 使用与分发 |
|---|---|
| [Python xport 3.6.1](https://pypi.org/project/xport/3.6.1/) | MIT。仅在独立测试中调用记录编码接口写入自设的虚构数据，未移植或打包第三方库。 |
| SAS 2021 年 10 月 [V5/V6](https://support.sas.com/content/dam/SAS/support/en/technical-papers/record-layout-of-a-sas-version-5-or-6-data-set-in-sas-transport-xport-format.pdf) 及 [V8/V9](https://support.sas.com/content/dam/SAS/support/en/technical-papers/record-layout-of-a-sas-version-8-or-9-data-set-in-sas-transport-format.pdf) 技术说明 | 只参考文件布局与数值规则。未在源码包和离线页中收录 C 子程序、PDF 或示例文件 |
| [MoonBit core](https://github.com/moonbitlang/core) | 工具链自带标准库，Apache-2.0 及其 NOTICE 所列来源。源码包不含编译产物。另行生成的单文件离线页内含项目 MIT、所用 core 版本的 Apache-2.0 LICENSE 和完整 NOTICE，可在页脚展开查看。未捆绑编译器 |
| [ReadStat](https://github.com/WizardMac/ReadStat) MIT 与 [pyreadstat](https://github.com/Roche/pyreadstat) 1.3.8 Apache-2.0 | 外部读写参照。仅在 Python 验证环境安装，不移植、不打包 |
| [pyreadstat 测试数据](https://github.com/Roche/pyreadstat/tree/59583c8441d1b0025177bd99e8b0b9b8421d1a8a/test_data/basic)、[haven](https://github.com/tidyverse/haven/tree/464867bb038fe05016ad9adc93cb432aada30337/tests/testthat/sas)、[xport](https://github.com/selik/xport/tree/be3413cd13d07ecda2aed1e1143bc150028211ab/test)、[SASxport](https://github.com/cran/SASxport/tree/667c25136fbf5eb4e0cb99fc534d457330f744d2/tests) | 仓库标注依次为 Apache-2.0、MIT、MIT、GPL-2。tools/corpus.py 按固定提交和 SHA-256 读取公开样本，仅用于外部互操作测试。xport 的 Python 测试只提取一段字节字面量，不执行外部代码。未对每份数据的独立再分发权限作推定。源包、库包和离线页都不含外部样本 |
| [Playwright Python](https://github.com/microsoft/playwright-python) 1.60.0 | Apache-2.0，测试时调用本机 Chrome 和 Edge。浏览器与自动化工具均不随包分发 |
| [pypdf 7.4.2](https://github.com/py-pdf/pypdf) 与 [SAS 官方资料](docs/sas.md) | pypdf 为 BSD-3-Clause，仅供测试。sas_reference.py 使用运行时下载并核对摘要的 SAS 论文，从 LIST 打印结果在临时目录重建数据，另对照 pyreadstat 样本及 SAS7BDAT 原生表。未分发论文、原生表、宏或样本。sas_roundtrip.sas 为自编测试，使用者需自备授权的 SAS 和相应宏 |
| pandas 3.1.0、NumPy 2.5.4、narwhals 2.31.0 | 测试依赖。pandas 为 BSD-3-Clause，NumPy 的 wheel 元数据列有 BSD-3-Clause、0BSD、MIT、Zlib 和 CC0-1.0，narwhals 为 MIT。只提供版本清单 |
| [MoonFrame](https://github.com/ihb2032/MoonFrame) Apache-2.0 与 [MoonXPT](https://github.com/any07557-wq/-MoonXPT) MIT | tools/competitors.py 的对照对象，源码只在本地 work 临时目录读取和编译，不加入发布包，固定版本见调查记录 |
| [DEMO_J](https://wwwn.cdc.gov/nchs/data/nhanes/public/2017/datafiles/DEMO_J.htm) 及 [BMX_J](https://wwwn.cdc.gov/nchs/data/nhanes/public/2017/datafiles/BMX_J.htm) | CDC/NCHS NHANES 2017–2018 公共使用数据，取自公开数据入口。仅用于格式互操作、行数和字段一致性核验。未打包原始记录、合表或个人样本。下载者应遵守 [NCHS 数据使用要求](https://www.cdc.gov/nchs/policy/data-user-agreement.html)，不得尝试识别个人 |
| examples、单元测试、tools/stress.mjs | 自编虚构仓库出货信息、手算向量及确定性生成器。测试文件留在临时目录 |
| pkg.generated.mbti | 由 moon info 从本项目代码产生。可复生成，排除于实现规模统计 |

仓库无 vendored 生产依赖。只打包受版本控制的项目内容。work、_build、对照项目、第三方安装包、测试数据、凭据和二进制文件不应进入包。另行分发含运行时的编译文件时应重新核对相应许可和 NOTICE。SAS 名称仅表示文件格式兼容目标，未获得厂商认证。
