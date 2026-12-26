# 01 真实基线证据：发现、认证、端口回退与拒绝

记录日期：2026-12-25（本机 PST）。本次部署生成的公开密钥编号为
`98b7d0af0974496d79e1978f2ffc78da`。下文所有日志均来自实际进程、系统 `dns-sd`/`lsof` 或设备画面采集；
PSK 从未打印或写入本记录。原始构建日志、完整进程日志与临时构建位于被忽略的 `tmp/`、`build/`。

## 环境与结论范围

- 主机：Apple M6 / macOS 27.2.1，Xcode 27.3，Swift 6.4.4。
- Mac 产物：`ShabbyTouchpadMac.app`，本记录采集时使用 ad-hoc hardened runtime，真实执行接收端、Bonjour 注册与 TCP/TLS 会话。
  2026-12-26 修复重建后辅助功能授权失效问题时，Mac 目标改为 Apple Development 团队签名；以下原始连接证据保留采集时状态。
- iOS 产物：`ShabbyTouchpad.app`，由当前源码构建，注入本次生成的私有 plist 资源，安装并在 iPhone 16 Pro 模拟器（iOS 18.3）运行。
  模拟器是原生 iOS 运行环境但**不是物理 iPhone**。
- 物理 iPhone 12 / iOS 18.7.1：Xcode 登录账户后使用实际个人团队重新签名、安装并启动成功；
  真机屏幕显示“已连接”，真实 Mac 接收端同时记录 TLS 1.3 PSK 会话，重新启动 app 后再次认证成功。详见第 7 节。

## 1. 凭证注入与公开边界

执行 `scripts/provision.sh` 仅输出公开编号与目标路径：

```text
Generated public key id: 98b7d0af0974496d79e1978f2ffc78da
Installed Mac receiver credential: ~/Library/Application Support/ShabbyTouchpadMac/receiver.json (mode 600)
Installed iOS private resource: .../apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist (mode 600)
The PSK was written only to the owner-only destinations above and was not printed.
```

`stat` 仅检查权限：Mac 配置目录 `drwx------`（`0700`）、文件 `-rw-------`（`0600`）；iOS 私有资源 `-rw-------`（`0600`）。
`git check-ignore` 确认 Mac 配置在工作区外、iOS 私有资源被 `/apps/iOS/ShabbyTouchpad/Generated/*` 忽略；
Git 只跟踪该目录的 `.gitkeep`。没有读取或输出正式密钥内容。

## 2. 首选端口 56767 的真实 Bonjour 与连接

直接运行构建产物 `build/DerivedData/Build/Products/Debug/ShabbyTouchpadMac.app/Contents/MacOS/ShabbyTouchpadMac`，
接收端日志（去敏原始摘录）：

```text
[receiver] starting receiver Shabby Touchpad 98b7d0af, protocol 1, key id 98b7d0af0974496d79e1978f2ffc78da
[receiver] advertising service=Shabby Touchpad 98b7d0af type=_shabby-touchpad._tcp port=56767 protocol=1 kid=98b7d0af0974496d79e1978f2ffc78da
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
```

系统 `dns-sd -B _shabby-touchpad._tcp local.` 实际发现：

```text
Browsing for _shabby-touchpad._tcp.local.
... Add ... local. _shabby-touchpad._tcp. Shabby Touchpad 98b7d0af
```

系统 `dns-sd -L 'Shabby Touchpad 98b7d0af' _shabby-touchpad._tcp local.` 解析到真实 SRV 与 TXT：

```text
Shabby\032Touchpad\03298b7d0af._shabby-touchpad._tcp.local. can be reached at <Mac>.local.:56767 (interface 29) Flags: 1
 kid=98b7d0af0974496d79e1978f2ffc78da v=1
```

`lsof -nP -iTCP:56767 -sTCP:LISTEN` 显示 `ShabbyTou` 实际在 `*:56767 (LISTEN)`。TXT 只有版本和公开编号，不含端口或 PSK。
随后原生 iOS app（注入同一部署资源）在该模拟器自动发现、连接并通过真实 OpenSSL 握手；接收端出现上面的
`connected using TLS 1.3 PSK`，iOS 顶部状态条显示“已连接”与 `TLSv1.3 · v1 · Shabby Touchpad 98b7d0af`。

![正常连接后的原生横屏应用](images/01-ios-simulator-connected.png)

截图来自 `xcrun simctl io ... screenshot`，横向全屏，无系统状态栏/Home 条；顶部为自绘薄状态条。

## 3. 占用 56767 后不抢占并回退真实高位端口

先停止基线接收端，再用临时 Python 进程仅监听 IPv6 wildcard TCP `56767`（不参与协议），确认它持有端口后启动同一个
Mac app。接收端没有抢占或退出，日志：

```text
[receiver] starting receiver Shabby Touchpad 98b7d0af, protocol 1, key id 98b7d0af0974496d79e1978f2ffc78da
[receiver] preferred port 56767 unavailable; binding another high port
[receiver] advertising service=Shabby Touchpad 98b7d0af type=_shabby-touchpad._tcp port=52344 protocol=1 kid=98b7d0af0974496d79e1978f2ffc78da
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
```

同时刻 `lsof`：

```text
Python    ... IPv6 ... TCP *:56767 (LISTEN)
ShabbyTou ... IPv6 ... TCP *:52344 (LISTEN)
```

系统 `dns-sd -L` 重新解析同一服务，实际公布的是回退端口 `52344`：

```text
Shabby\032Touchpad\03298b7d0af._shabby-touchpad._tcp.local. can be reached at <Mac>.local.:52344 (interface 29) Flags: 1
 kid=98b7d0af0974496d79e1978f2ffc78da v=1
```

已经在运行的 iOS 客户端没有硬编码 56767：接收端切换端口后，它经 Bonjour 再解析自动重连到 `52344`，接收端再次记录
`connected using TLS 1.3 PSK`。临时占位进程随后自然超时结束；接收端仍在自己已绑定的 `52344` 上服务。

## 4. 错误共享密钥被真实 TLS 拒绝，不进入已连接

为不触碰正式匹配密钥，复制**已构建的模拟器 app bundle** 到被忽略的 `tmp/evidence/WrongKey.app`，只将副本内的
私有资源替换为：相同公开编号 `98b7d0af…`、随机生成但不同的 PSK。新随机值直接写入 owner-only 临时文件，从未打印；
Mac 正式配置与原始源码私有资源保持不动。

在真实接收端仍运行于回退端口 `52344` 时，安装并启动错误密钥副本，等待后系统截图显示橙色“认证失败”，没有进入已连接，
也没有显示 TLS/协议详情：

![相同公开编号但错误 PSK 的真实拒绝](images/01-ios-simulator-auth-failed.png)

接收端同时记录（完整尾段只公开错误分类）：

```text
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
[receiver] client transport closed
[receiver] rejected client session: authenticationFailed
```

第一条 `connected` 是此前正确客户端。错误客户端启动后只产生一次 `authenticationFailed`；再等待 4 秒检查，
`rejected_count=1` 且没有新增连接或心跳，符合认证失败不自动重试。服务端回到等待状态继续可用，没有接受错误密钥为业务会话。

## 5. 生命周期：后台取消，前台重新发现认证

重新安装原始正确部署的模拟器 app 后恢复连接。然后启动另一个模拟器 app（设置）使触控 app 进入后台，再重新启动触控 app。
接收端的实际事件计数与尾段：

```text
transport_closed_count=2
connected_count_after_restore=2
connected_count_after_resume=3
[receiver] client transport closed
[receiver] rejected client session: authenticationFailed
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
[receiver] client transport closed
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
```

即进入后台时连接被关闭，回到前台后从 Bonjour 重新发现并完成新认证，而非维持后台会话。

## 6. 确定性安全测试与构建

`xcodebuild ... -scheme ShabbyProtocol ... build-for-testing` 成功，`xcrun xctest DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest`
退出码 0。以真实 OpenSSL 运行，不替身认证路径；发现与时钟在确定性测试中可注入。最终回归套件共 20 个测试通过：

- 正确凭证完成 TLS 1.3 PSK 握手、协商 ALPN、应用域 nonce 确认与心跳确认。
- 同公开编号但不同 32 字节 PSK 在两侧均失败为 `.authenticationFailed`。
- 握手前直接或分片投递 `0x17` 应用记录得到 `.unauthenticatedApplicationData`，不产生已连接或心跳；畸形前缀 fail-closed。
- 握手后翻转真实密文认证标签得到 `.integrityFailure`，不产生心跳副作用；相同合法密文第二次注入被拒为 `.integrityFailure`，
  不再次产生心跳确认。
- 明文 HTTP 到接收端与随机垃圾到客户端均被拒为协议错误，绝不成为 connected。
- 注入时钟验证每秒心跳和 5 秒无合法入站/未决 ping 超时，超时后不再发送任何帧。
- TXT 编解码/畸形输入、KeyID/PSK 长度、凭据脱敏、受限目录/文件与过宽权限拒绝、凭据缺失/无效配置/无匹配/协议错误及 DNS-SD 权限错误码分类。
- 真实 `NWListener`/`NWConnection` 本机 TCP 集成：错误 PSK 经完整连接器被两侧拒绝，随后正确客户端可以完成 TLS 1.3、
  ALPN 与协议协商，服务器状态含唯一活跃会话；两个同编号的错误接收端各只被尝试一次并同时保持封锁；
  认证拒绝后唯一替代候选传输失败时进入可重试的查找状态，不卡在认证中。

实际构建 `ShabbyTouchpadMac` 与 `ShabbyTouchpadIOS`（arm64 iOS Simulator）均 `BUILD SUCCEEDED`。
本环境 `xcodebuild test` 存在 PTY 初始化问题，因此使用 `build-for-testing` 产物直接运行 `xctest`；最终结果为实际执行 20 个测试、
0 失败、退出码 0。链接器可能打印 OpenSSL 归档旧平台版本的警告，不影响上述运行。

只读审查后的最终源码重新构建两个 app 并做冒烟：最终 `ShabbyTouchpadMac` 与重新安装的最终模拟器 app 再次完成真实 TLS 1.3 PSK。
最终接收端原始日志 `tmp/evidence/mac-app-final.log` 记录加载正式凭据、绑定 `56767`、`connected using TLS 1.3 PSK`。
`lsof` 同时确认最终 `ShabbyTou *:56767`，替换后的最终截图保存在 `docs/evidence/images/01-ios-simulator-connected.png`。
后台取消与前台重连的真实事件见第 5 节。上述运行后测试进程已停止、模拟器已关闭。

## 7. 物理 iPhone 12 / iOS 18.7.1 真机连接

首次尝试时 Xcode 尚未登录账户，且工程团队配置与本机账户不匹配，构建报无账户或描述文件错误。Xcode 登录账户后，
CLI 一度仍读取旧团队配置；只读检查 Xcode 偏好元数据确认实际可用团队后，将 `project.yml` 与生成工程的
`DEVELOPMENT_TEAM` 更新为可用团队。公开记录不保留开发者账户与团队标识，也未打印密码或任何签名私钥。设备本次已上线：

```text
Name   Identifier                              State      Model                Fidelity
iPhone <iPhone-UDID> (UDID)                  connected  iPhone 12 (iPhone13,2) physical
Developer Mode Status: Enabled (1)
OS Version: 18.7.1
```

实际真机签名构建退出码 0，产物为 `build/DerivedData/Build/Products/Debug-iphoneos/ShabbyTouchpad.app`：

```text
$ xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadIOS \
    -configuration Debug -destination 'generic/platform=iOS' \
    -derivedDataPath build/DerivedData -allowProvisioningUpdates build
** BUILD SUCCEEDED **
device-build exit=0
signed-app=1

$ xcrun devicectl device install app --device <iPhone-UDID> \
    build/DerivedData/Build/Products/Debug-iphoneos/ShabbyTouchpad.app
App installed:
• bundleID: dev.shabby.touchpad.ios
device-install exit=0
```

首次进程启动请求曾返回“profile has not been explicitly trusted by the user”；在设备侧完成信任后，再次启动成功：

```text
$ xcrun devicectl device process launch --terminate-existing \
    --device <iPhone-UDID> dev.shabby.touchpad.ios
Launched application with dev.shabby.touchpad.ios bundle identifier.
launch exit=0
```

`devicectl device info processes` 确认真机上运行 `ShabbyTouchpad`（新 PID `45976`）；随后真实 Mac 接收端进程日志
`tmp/evidence/mac-app-device.log` 记录同一正式部署资源的首选端口广播、终止旧会话与重新认证：

```text
[receiver] starting receiver Shabby Touchpad 98b7d0af, protocol 1, key id 98b7d0af0974496d79e1978f2ffc78da
[receiver] advertising service=Shabby Touchpad 98b7d0af type=_shabby-touchpad._tcp port=56767 protocol=1 kid=98b7d0af0974496d79e1978f2ffc78da
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
[receiver] client transport closed
[receiver] connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1
```

两次 `connected` 分别来自真机上首次成功运行的 app（PID `45963`）及随后 `--terminate-existing` 重启的新进程（PID `45976`）。
`lsof` 确认实际 Mac 接收端 `ShabbyTou` 在 `*:56767 (LISTEN)`。在首次连接后等待超过 6 秒再次采集，物理手机仍显示“已连接”；
接收端没有关闭/拒绝事件，直到显式重启手机 app 才关闭旧会话并完成第二次真实握手。

以下是从物理 iPhone 12 的真实屏幕录制 `tmp/evidence/iphone12-connected.mp4`（2532×1170、H.264、`devicectl device capture screenrecording`）提取的原始帧：

![真实 iPhone 12 连接真实 Mac 接收端后的屏幕](images/01-iphone12-connected.png)

真机画面确认为横屏全屏、无系统状态栏或 Home 条，左侧绿色小圆点与“已连接”，右侧
`TLSv1.3 · v1 · Shabby Touchpad 98b7d0af`；状态来自实际真机 socket 与 Mac 接收端日志的一致结果。
画面顶部中央的灰色同心圆形浮层是手机/录屏侧的系统指针覆盖，不是 Shabby Touchpad 的应用控件，也不属于顶部状态胶囊。
真机验证了正确正式凭据的发现、首选端口认证、持续心跳与显式重启重连；错误共享密钥的可见“认证失败”界面证据仍来自第 4 节同源码模拟器构建。
