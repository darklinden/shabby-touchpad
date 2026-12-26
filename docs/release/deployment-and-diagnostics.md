# 部署、安装、轮换与故障诊断

本文面向第一次在自己的 Mac 和 iPhone 上部署 Shabby Touchpad 的使用者。首版是个人私有安装，
不支持 App Store 分发、后台常驻控制、跨公网 NAT 穿透或逐设备身份管理。验证边界与最终验收状态见
[设备验收与发布说明](../evidence/10-device-acceptance-and-release-notes.md)。

## 1. 先分清哪些东西可以公开

- **开源仓库不得包含生产密钥。** 仓库里的固定 PSK 只位于 `Tests/`，是公开的测试夹具，绝不能拿来部署。
  不提交 `receiver.json`、`PrivateDeployment.plist`、`deployments/`、`backups/` 或带凭据的构建产物。
- **只有不含密钥的 Mac 接收端二进制可以公开分发。** 接收端运行时从本机用户目录读取部署配置，安装包本身不嵌入 PSK。
- **含真实部署凭据的 iPhone 安装包是私有产物。** `apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist`
  会被复制进 app bundle；用真实部署资源构建的 `.app`/`.ipa` 不得上传到公开 Release、公开 CI artifacts、论坛或网盘公开链接。
- **未注入资源的干净 iPhone 构建不含密钥。** 它只会显示“未配置密钥”，不会启动发现或连接。不要把测试夹具或别人的 plist 塞进公开构建。

## 2. 准备工具与部署凭据

需要一台 Apple Silicon Mac、Xcode 27、已登录且能为本机与真机签名的 Apple Development 团队，以及基线设备
iPhone 12／iOS 18.7.1 与当前 Mac。以下命令均在仓库根目录执行。

1. 如果尚未准备 OpenSSL，先按 [README](../../README.md#构建准备) 运行 `scripts/bootstrap-openssl.sh`。
   它固定 OpenSSL 4.1.1 源码哈希并生成三平台静态 XCFramework。
2. 在信任的本地终端生成并注入一次部署：

   ```bash
   scripts/provision.sh
   ```

   默认只生成一把随机 256 位 PSK 和独立的 32 位小写十六进制公开编号。Mac 配置写入
   `~/Library/Application Support/ShabbyTouchpadMac/receiver.json`，目录权限 `0700`、文件 `0600`；
   iPhone 私有资源写入被 Git 忽略的 `apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist`，权限 `0600`。
   脚本只打印公开编号和路径，不打印 PSK、配置内容或字节数组。
3. 不要把 `tmp/` 或 `backups/` 里的副本加入 Git。需要隔离试跑时，使用
   `--mac-config PATH --ios-plist PATH` 指向仅本用户可访问的私有目录。

首次构建前，把 `project.yml` 中两处 `DEVELOPMENT_TEAM` 的占位符 `YOUR_TEAM_ID` 改成自己的 Apple Developer Team ID；安装了 XcodeGen 2.49.1 后运行
`xcodegen generate --spec project.yml --project .`。直接修改生成的工程而不是 `project.yml` 会在下次生成时被覆盖。

## 3. 构建与安装发布候选

### 3.1 Mac 菜单栏接收端

Debug 构建用于开发，Release 验收应使用：

```bash
scripts/build-mac-release.sh
codesign --verify --deep --strict --verbose=2 \
  /Applications/ShabbyTouchpadMac.app
open /Applications/ShabbyTouchpadMac.app
```

脚本无额外参数，使用 Release 配置、`platform=macOS,arch=arm64` 和固定 DerivedData 路径
`build/DerivedDataReleaseMac` 构建，对构建产物和待安装副本做严格签名核验，然后安装到
`/Applications/ShabbyTouchpadMac.app` 并输出该路径；可用 `--help` 查看用法。若同名旧进程正在运行，
脚本会先请求它正常退出，再替换应用并重新打开；旧进程未能退出时不会替换已安装的应用。需要自定义工程参数时，
可直接运行 `xcodebuild` 并指定所需参数。

把 app 放在稳定位置再授权。它使用 Apple Development 证书签名，同一证书签名的后续重建通常保留辅助功能授权；
换证书、换 Team 或从 ad-hoc 构建迁移后需要重新授权。应用没有登录项、守护进程或开机自启。

公开 Mac 二进制前执行脱敏检查：

```bash
scripts/verify-release.sh --mac-app \
  "/Applications/ShabbyTouchpadMac.app"
```

检查器从 Git 索引读取拟提交的已跟踪 blob，不以后续工作树编辑为准，也不读取你的部署文件或输出被扫描内容。所有不在 `Tests/` 下的被跟踪文件
（包括 `Sources/`、`apps/`、`docs/`、`scripts/` 和仓库根文件）都不得含夹具定义所载的编码或原始 PSK 字节；在 `Sources/`、`apps/Mac/`、
`apps/iOS/` 的生产源码中还额外拒绝任意 32 字节 Base64 密钥。扫描所需的夹具定义同样取自索引中的 `Tests/ShabbyProtocolTests/TestSupport.swift`，
包括静态 Base64 密钥与 `Array(32...63)` 派生的原始密钥，不在检查器内另抄一份。被跟踪的凭据/备份/生成资源也直接拒绝，Mac 包则另拒绝内嵌的
`PrivateDeployment.plist`、`receiver.json` 与编码后的夹具 PSK。签名哈希目录 `_CodeSignature` 和编译代码中自然出现的普通原始字节序列不作为产物凭据证据，
因此它不替代下面的无配置启动检查与真机验收。

### 3.2 私有 iPhone 安装包

先完成本机注入，并连接已解锁、已信任此电脑且开启了 Developer Mode 的物理 iPhone，再运行：

```bash
scripts/build-ios-release.sh
```

脚本以 Release 配置、`generic/platform=iOS` 归档到 `build/DerivedDataReleaseIOS/Archives/ShabbyTouchpadIOS.xcarchive`，
使用自动开发签名导出到 `build/ios-release/ShabbyTouchpad.ipa`，核验该 IPA 内 `Payload/ShabbyTouchpad.app` 的签名，
再安装到目标物理 iPhone 并启动 `dev.shabby.touchpad.ios`。默认只接受唯一已配对并开机的物理 iPhone；多台时运行
`scripts/build-ios-release.sh --device <iPhone-UDID>`，可用 `--help` 查看用法。导出后的 IPA、归档和解包安装副本放置在
被 Git 忽略的 `build/` 下并限制为当前用户访问，其中包含部署凭据，验收后须清理到回收站，不要归档到公开位置。

需要持续观察诊断日志时，可另行对已安装应用执行：

```bash
xcrun devicectl device process launch --device <iPhone-UDID> \
  --terminate-existing --console dev.shabby.touchpad.ios
```

`--console` 会持续附着到应用退出。

首次真机安装还需在设备上信任开发者、打开开发者模式，并在首次发现时允许“本地网络”。

## 4. 辅助功能授权与第一次连接

1. 在 iPhone 横屏打开应用。若安装包没有可用资源，会显示“未配置密钥”；若资源损坏会显示“密钥配置错误”。
2. 在 Mac 菜单栏点击 Shabby Touchpad 盾牌。未授予辅助功能时显示橙色“需要辅助功能授权”，可点击
   “打开辅助功能设置”，或在“系统设置 → 隐私与安全性 → 辅助功能”中打开 Shabby Touchpad。
3. 接收端同时检查 `AXIsProcessTrusted()` 与 `CGPreflightPostEventAccess()`；两者通过且实际事件可创建才显示可操作状态。
   缺少权限、运行中被撤销、系统拒绝事件或无法创建事件时，不会把网络认证成功显示成可操作的“已连接”。
4. 若 iPhone 未弹出本地网络询问或已误拒，在“设置 → 隐私与安全性 → 本地网络”允许 Shabby Touchpad，再回到前台。
5. 两端在同一可互通局域网时，手机顶部应显示“已连接”以及 `TLSv1.3 · v1 · <服务名>`；Mac 面板应显示实际端口、协议版本、
   公开密钥编号、服务名、TLS 版本与密码套件。默认 TLS 1.3 会话套件为 `TLS_AES_256_GCM_SHA384`。
6. 默认首选 TCP `56767`。若该端口已被其他进程占用，接收端不会抢占对方，而是监听另一个高位端口并把真实端口写进
   Bonjour SRV；手机连接公布端口，无需手工配置端口。

## 5. 推荐的安全轮换与停用

默认部署只预置当前一把密钥，不提前塞入未来密钥。真正轮换时：

1. **新增并广播新钥。** 运行 `scripts/provision.sh --rotate`。它只新增一把新随机钥，保留两端已有显式条目，把 Mac
   配置 `activeKeyID` 切到新编号。无需停止接收端；运行中的接收端检测到配置变化后原地更新广播。旧钥仍启用时，以旧钥认证的活动会话不会被无故终止。
2. **构建并安装更新手机。** 用更新后的 plist 重新构建私有 iPhone app 并安装。新安装包包含旧、新显式条目；
   尚未更新的旧安装包只有旧钥，看到新广播会明确报“未找到匹配密钥”，不会猜钥或索取密钥。先确认更新手机已用新钥连上。
3. **停用旧钥。** 运行 `scripts/provision.sh --deactivate <OLD_PUBLIC_KEY_ID>`。脚本拒绝移除最后一把密钥。
   运行中的接收端会拒绝旧钥的新认证，并终止已经用旧钥认证的活动会话，走统一的左键安全释放路径；不会终止其他仍启用条目认证的会话。
   此后旧安装包重连失败，重新构建的更新手机继续使用新钥。

也可以用 `--force` 生成全新的单钥部署并覆盖目标；这会立即使所有旧安装包无法认证，必须重新构建并安装手机 app。
若旧钥或备份曾进入公开仓库/公开产物，应把它视为已泄露，立即换一组全新的部署凭据，而不是只删除 Git 工作区文件。

## 6. 按现象诊断

界面、错误与日志只展示公开编号、服务名、端口、协议/TLS 版本或错误分类，不展示 PSK。排障时不要粘贴
`receiver.json`、`PrivateDeployment.plist`、备份文件或调试器内存。手机加 `--console` 启动可从公开 stdout/stderr 看发现、认证与断开原因；
Mac 从终端启动接收端可看 `[receiver]` 公开日志。

### 6.1 Mac 接收端

| 界面/日志现象 | 含义与处理 |
| --- | --- |
| “配置错误”“未找到接收端凭据” | 默认配置尚未生成，或运行账户的 HOME 不是注入时账户。运行 `scripts/provision.sh`，确认 `~/Library/Application Support/ShabbyTouchpadMac/receiver.json` 存在。 |
| “凭据文件权限过宽” | 文件不是 `0600` 或目录不是 `0700`。重新运行注入脚本或修正为仅当前用户可读写；不要放到共享目录或公开仓库。 |
| “无法读取接收端凭据文件” | 路径是目录、符号链接目标异常、所有者不对或沙箱/磁盘权限阻止读取。用 `stat` 检查元数据，不要打印内容。 |
| “凭据文件无效” | JSON 损坏、版本不符、编号格式错误、密钥不是 32 字节 Base64 或 active 不在 keys 中。用可信备份恢复或 `--force` 重新部署后重建手机。 |
| 面板仍等待、手机找不到 | 确认两端在同一可达局域网；查 Mac 面板真实发布端口/服务名。`lsof -nP -iTCP:56767 -sTCP:LISTEN` 可看首选端口是否被别的进程占用；占用时看面板公布的另一个高位端口，而不是手工让手机猜端口。 |
| “TCP 监听器启动失败” | 系统拒绝监听或没有可用网络接口。检查防火墙/本地网络条件后重启接收端；普通首选端口占用应自动回退，不是此错误。 |
| 橙色“需要辅助功能授权” | 在系统设置开启 Shabby Touchpad 辅助功能。重建后若仍显示，确认使用稳定签名证书并把 app 放固定路径，移除旧条目后重新添加授权。 |
| “指针注入不可用”／“系统无法创建指针事件”／“系统拒绝了指针注入” | 授权被撤销、事件创建失败，或目标处于安全输入/密码框/登录界面等拒绝合成输入的场合。先移出安全输入并确认授权；系统拒绝时不要把它当作已注入。 |
| “认证错误”“共享密钥不匹配或凭据无效” | 真实 TLS 1.3 PSK 握手失败，可能两端凭据不同或密文被改。重新从同一部署注入并重建手机；不会自动换钥或降级明文。 |
| “连接已断开”“心跳超时” | Wi-Fi 切换、休眠、对端退出或网络中间盒丢包/阻断。保持前台或重新开始后让手机重新发现；反复发生时检查 AP 客户端隔离、访客网络、VLAN/VPN 是否阻断 Bonjour 和双向 TCP。 |
| “停止时按键释放失败” | 仍可能有物理左键按下，停止未确认成功。恢复辅助功能/注入可用性，点击“重试释放并退出”，直到确认释放成功；不要用强制退出冒充已安全释放。 |

### 6.2 iPhone 应用

| 状态 | 含义与处理 |
| --- | --- |
| “未配置密钥” | app bundle 没有 `PrivateDeployment.plist`，通常是在注入前构建或只带 `.gitkeep`。先运行注入，再清理构建缓存并重装私有构建。 |
| “密钥配置错误” | 内嵌 plist 不可读、格式/版本错误、编号或 PSK 长度错误。重新运行注入并重建；不要手改二进制密钥。 |
| “未找到匹配密钥” | Bonjour 广播的公开编号不在本安装包明确预置的条目中；日志会写“not preset”。更新手机安装包以加入新钥，或回退接收端广播到手机已预置且启用的另一把。不会自动尝试其他预置或请求密钥。 |
| “认证失败”“会话认证失败” | 广播编号匹配但真实 PSK 不同、密文被改或协议标识不符。两端应从同一部署/轮换阶段构建；恢复后回到前台或重新打开以清除本轮认证锁定，不自动信任新密钥。 |
| “协议不匹配” | 协议版本、ALPN 或应用层标识不一致，或同名 `_shabby-touchpad._tcp` 服务不是本应用。使用同一版两端；必要时停止无关服务。 |
| “需要本地网络权限” | iOS 拒绝本地网络访问，Bonjour 无法启动。到“设置 → 隐私与安全性 → 本地网络”允许；系统拒绝后应用不能绕过。 |
| “网络不可用”“网络发现错误” | 手机未加入可达局域网或 Bonjour 被网络阻止。确认 Wi-Fi/本地网络可用、未开只允许客户端互访受限的隔离网络；回到前台后自动重试。应用不提供热点、AWDL、BLE 或 USB 传输回退。 |
| 连接后短暂断开又恢复 | 传输层暂时失败会重新启动发现并退避重试，不把暂时断线记为认证失败；若接收端关闭或换到回退端口，等新 Bonjour 结果重新认证。旧手势不会重播。 |
| 顶部条点不开设置 | 触控区只保留顶部薄条；点按或长按约 0.4 秒打开设置。打开设置会立即暂停输入并释放进行中的拖动，返回后需新落指。 |

## 7. 协议依据、共享凭证威胁与系统限制

- 实际实现使用 OpenSSL **4.1.1** 的标准 TLS 1.3 external PSK 接口，不是自创握手或明文降级。只允许
  `TLS_AES_256_GCM_SHA384`，协商组列表 `X25519:P-256:P-384` 且必须完成 (EC)DHE，ALPN 仅 `shabby-touchpad/1`；
  不配置证书回退、tickets、会话缓存、重协商、压缩或 0-RTT。设计细节与引用见[安全设计](../security/01-secure-lan-psk.md)。
- 部署 PSK 是两端共享的对称秘密。拿到 app bundle、设备或进程内存的人可以提取它，拥有同一把 PSK 的设备既可冒充手机，
  也可冒充接收端。协议只证明对端完成了对应密钥的持钥认证，**不提供逐设备身份、抗提取、抗克隆或远程证明**。
  停用某个编号只影响受管接收端及其新会话，不能抹掉已提取副本，也不能阻止持有旧钥者冒充旧接收端欺骗尚未更新的旧手机。
- 手机只在活跃前台触控模式连接；锁屏、切后台、来电打断、终止时不依赖后台常驻控制。应用内状态机保证可观察的正常终止、
  断连、超时、权限变化与故障路径尝试安全释放；操作系统崩溃、强制杀进程或物理断电不在保证范围。
- 注入只使用需要辅助功能授权的公开事件 API，不安装内核扩展或虚拟 HID。系统对安全输入、密码框、登录/锁屏界面或
  其他受保护目标拒绝合成事件属于实际限制；应用会把可观察到的拒绝显示为不可用，但无法保证所有受保护场景都能检测或兼容。
- 当前未完成真机人工手势、异常与测量验收，因此发布说明不承诺固定毫秒 SLA。没有“理论支持”签收的未验证项；
  详见[最终验收矩阵](../evidence/10-device-acceptance-and-release-notes.md)。
