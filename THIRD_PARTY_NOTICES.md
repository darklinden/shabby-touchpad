# 第三方软件声明

本项目自身编写的源代码和文档按根目录 [LICENSE](LICENSE) 中的 MIT License 发布。下列第三方组件保留各自许可证；其条款不因项目的 MIT License 而改变。

## OpenSSL 4.1.1

- 项目用途：[bootstrap-openssl.sh](scripts/bootstrap-openssl.sh) 下载并校验固定版本的 OpenSSL 源码，构建 macOS、iOS 与 iOS Simulator 使用的 `OpenSSL.xcframework`。`ShabbyProtocol` 静态链接其中的库。
- 分发方式：OpenSSL 源码与预编译框架位于被忽略的 `tmp/`、`vendor/openssl/`，不随 Git 仓库提交。它们由使用者运行脚本单独获取和构建。
- 许可证：Apache License 2.0。随附 OpenSSL 官方发行包中的许可证全文 [OpenSSL LICENSE.txt](third_party/openssl/LICENSE.txt) 与归属声明 [OpenSSL ACKNOWLEDGEMENTS.md](third_party/openssl/ACKNOWLEDGEMENTS.md)。
- 上游项目：[OpenSSL](https://github.com/openssl/openssl)。

分发链接了 OpenSSL 的应用二进制、框架或其他产物时，应遵守 Apache License 2.0 的署名、许可证副本及其他适用要求，并保留 OpenSSL 及其包含组件的归属声明。本声明不改变第三方组件的版权或专利授权；具体合规义务以相应许可证全文为准。
