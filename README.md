# Shabby Touchpad

原生 macOS 菜单栏接收端、iPhone 横屏应用与共享安全会话协议。本仓库目前实现工单
[01: 真实设备间的安全发现与会话](.scratch/touchpad/issues/01-secure-lan-session.md)、
[02: 单指相对移动直达 Mac](.scratch/touchpad/issues/02-pointer-to-mac.md)、
[03: 点击、普通双击与“不拖拽”边界](.scratch/touchpad/issues/03-click-semantics.md)、
[04: 双指滚动、右键与偏好设置](.scratch/touchpad/issues/04-scroll-right-click-settings.md)、
[05: 握持防误触与多指排他](.scratch/touchpad/issues/05-palm-rejection-and-chord-ownership.md) 与
[06: 唯一拖拽：三指拖动](.scratch/touchpad/issues/06-three-finger-drag.md)：
设备通过 Bonjour 发现，使用标准 TLS 1.3 外部预共享密钥完成双向认证，再把单指相对移动经认证加密会话送到
Mac，由公开辅助功能接口注入光标、左键单击、普通双击、双指右键、二维像素滚动与惯性，以及经一次触觉确认后
按三指相对位移保持左键的拖动。iPhone 可从顶部状态区域进入设置，调整指针灵敏度和自然滚动并查看只读连接诊断。
键盘与剪贴板尚未实现。

## 组成

- `Sources/CTLSCore`：OpenSSL 4.1.1 的薄 C 封装，直接使用标准 TLS 1.3 external PSK API。
- `Sources/ShabbyTouchpadDomain`：不依赖 UIKit、网络或系统时钟的纯 Swift 领域模块；触点、单指、双指与三指拖拽手势引擎、掌缘防护与多指排他、点击/滚动/惯性配置、偏好持久化、暂停与恢复入口、亚像素累计和注入端口都在这里。
- `Sources/ShabbyProtocol`：凭证、有限域帧、真实 TLS 会话、Bonjour TXT/SRV、TCP 通道、接收端、客户端连接器与 macOS 辅助功能注入适配器；右键、滚动和拖拽起止与相对移动都走同一认证加密会话。
- `apps/Mac/ShabbyTouchpadMac`：`LSUIElement` SwiftUI `MenuBarExtra` 菜单栏应用，默认绑定 TCP `56767`，显示真实注入可用性。
- `apps/iOS/ShabbyTouchpad`：仅横屏的 SwiftUI 应用壳，顶部为展示连接状态并可点按或长按打开设置的胶囊，其余区域采集稳定触点身份、把实际触控面尺寸交给掌缘防护并驱动纯手势引擎与惯性帧。
- `Tests/ShabbyProtocolTests`：不替换 TLS、认证或密码实现的确定性测试，以及真实本机 TCP/Bonjour 路径的集成测试。
- `scripts/bootstrap-openssl.sh`：校验官方源码哈希并构建三平台静态 OpenSSL 的 `OpenSSL.xcframework`。
- `scripts/provision.sh`：生成并注入一次部署的随机 256 位 PSK 与公开密钥编号。
- [真实基线证据](docs/evidence/01-secure-lan-session.md) 与 `docs/evidence/images/` 下的模拟器及物理 iPhone 截图。

## 构建准备

要求 Apple Silicon Mac、Xcode 27 与可用的 iOS 18+ 模拟器或设备 SDK。先准备被 `.gitignore` 忽略的 OpenSSL：

```bash
scripts/bootstrap-openssl.sh
```

脚本固定下载 OpenSSL `4.1.1`，校验官方源码 SHA-256
`cb6a1080edd2f71fd0cf785d57df479fe67998aa166151f407cb50e50db8fc62`，构建
macOS arm64、iOS arm64 与 iOS Simulator arm64，生成 `vendor/openssl/OpenSSL.xcframework`。
`libOpenSSL.a` 静态链接进 `ShabbyProtocol.framework`，不是运行时依赖。仓库提交由 XcodeGen 生成的
`ShabbyTouchpad.xcodeproj`；修改 `project.yml` 或增删显式文件后用 XcodeGen 2.49.1 重新生成：

```bash
xcodegen generate --spec project.yml --project .
```

## 生成与注入部署凭证

先退出正在运行的 Mac 接收端，然后在信任的本地终端运行：

```bash
scripts/provision.sh
```

- 每次调用用系统 CSPRNG 生成独立随机 256 位 PSK 和独立的 32 位小写十六进制公开密钥编号。
  编号不参与密钥派生。
- Mac 配置默认写入 `~/Library/Application Support/ShabbyTouchpadMac/receiver.json`，目录权限 `0700`、文件权限 `0600`。
- iPhone 私有资源写入被 Git 忽略的 `apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist`，文件权限 `0600`，
  作为文件夹引用复制进 app bundle。干净的签出只包含该目录的 `.gitkeep`，不会编译出默认密钥。
- 脚本只输出公开密钥编号与目标路径，不打印 PSK、base64、字节数组或配置文件内容。实际生成物不进入 Git。
- 已存在目标时脚本拒绝覆盖。`--force` 会生成全新部署并覆盖两侧目标，使旧手机无法再通过认证；之后必须重启接收端并重新安装手机 app。
  本切片不保留未来密钥、不提供逐设备密钥列表或在线吊销。
- `--mac-config PATH`、`--ios-plist PATH`、`--no-mac`、`--no-ios` 可用于隔离环境。不要把生成的 plist 复制回仓库或放到共享构建产物。

PSK 是安装包内的对称秘密，持有者可提取。持有者既能冒充手机连接接收端，也能冒充接收端欺骗手机；
本项目不提供抗提取、设备证明、逐设备身份或抗克隆，只适合个人自用和可信局域网。
Bonjour、日志、错误、界面和仓库只包含公开编号、服务名、协议版本、端口与会话算法名称。

## 构建与运行

### macOS 菜单栏接收端

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadMac \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/ShabbyTouchpadMac.app
```

Mac 目标使用当前登录账户的 Apple Development 证书与团队 `YOUR_TEAM_ID` 自动签名并启用 Hardened Runtime。这样指定要求绑定到稳定的证书身份，
不再像 ad-hoc 构建那样每次编译都因 cdhash 改变而使既有辅助功能授权失效；同一证书签名的后续重建保留授权。首次启用，或从旧 ad-hoc 构建迁移到
证书签名后，仍需在“系统设置 → 隐私与安全性 → 辅助功能”重新授权一次。应用仅手动启动，
不包含登录项、守护进程或自动启动注册。点击菜单栏盾牌打开面板：显示等待、已连接或配置/监听错误；
等待或连接时显示实际端口、协议版本、公开密钥编号和 Bonjour 服务名；连接后显示 TLS 版本、密码套件与客户端公开编号。
“退出 Shabby Touchpad”会先停止监听与当前会话再终止应用。

无凭据、文件不可读、目录或文件权限过宽、格式无效时，应用显示“配置错误”并拒绝开始监听。

首次使用前须在“系统设置 → 隐私与安全性 → 辅助功能”允许 Shabby Touchpad。权限检查同时确认
`AXIsProcessTrusted()` 与 `CGPreflightPostEventAccess()`；未授权、授权在运行中被撤销、系统无法创建事件或拒绝
实际光标移动时，接收端显示橙色“需要辅助功能授权”或“指针注入不可用”并给出原因，绝不把网络认证成功显示成
可操作的“已连接”。面板提供“打开辅助功能设置”，授权恢复后轮询状态会自动转为“已连接”；手机只在已认证会话中
发送相对移动，接收端只在自身确认可注入时才把它交给系统，不可注入时界面持续显示原因。

### iOS 横屏应用

在 Xcode 中打开 `ShabbyTouchpad.xcodeproj`，选择 `ShabbyTouchpadIOS` scheme。工程当前配置为已登录 Xcode 的个人团队
`YOUR_TEAM_ID`；换用其他账户时把 `project.yml` 的 `DEVELOPMENT_TEAM` 改为对应团队后重新生成。
连接真机、信任电脑并开启 Developer Mode，首次使用还需在设备上信任开发者证书并允许“本地网络”。

物理 iPhone 签名构建、安装与启动：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadIOS \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData -allowProvisioningUpdates build
xcrun devicectl device install app --device <iPhone-UDID> \
  build/DerivedData/Build/Products/Debug-iphoneos/ShabbyTouchpad.app
xcrun devicectl device process launch --device <iPhone-UDID> dev.shabby.touchpad.ios
```

上述真机签名构建需要当前登录账户可访问钥匙串与描述文件；在已登录且有对应个人团队的本机已验证。

Apple Silicon 模拟器构建：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadIOS \
  -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/DerivedData ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
xcrun simctl install booted build/DerivedData/Build/Products/Debug-iphonesimulator/ShabbyTouchpad.app
xcrun simctl launch booted dev.shabby.touchpad.ios
```

应用只有横屏左右方向，隐藏系统状态栏与 Home 指示条。极薄的顶部胶囊显示真实连接状态：
“正在查找接收端…”、“正在认证…”、“已连接”、“认证失败”、“未配置密钥”、“未找到匹配密钥”、
  “协议不匹配”、“密钥配置错误”或网络/本地网络权限错误。连接后右侧显示 `TLSv1.3 · v1 · 服务名`。
  状态条底层保持不接收触控面输入，其上覆盖一个透明可访问控件：点按或长按约 0.4 秒打开设置。
  底层触控视图在顶部保留区内 `point(inside:)` 与 `hitTest` 都拒绝命中，因此该区域不是触控面。
  其余触控面把稳定的触点身份、位置与 `UITouch.timestamp` 交给纯手势引擎：
  单指总位移超过移动容差后，按屏幕点位移、灵敏度和速度加速曲线产生相对指针效果；相同手指位移从触控面任意起点出发
  得到相同结果，不映射绝对屏幕坐标。单指在点击时限内落下并抬起、位移不超过容差且未被多指接管时，只在抬起时产生
  一次左键点击；时限内的小抖动先被缓冲，不会先发送指针移动。第一击后在双击窗口内快速、位移很小的第二击产生点击次数
  为二的第二次左键点击。超过点击时限仍按住时没有输出，之后移动只按普通单指移动处理，松手不补点击；第二击同样不会
  转为拖拽或保持左键。超过容差后的普通移动在抬起时也不会补成点击。离开 `connected`、切后台或取消触点会清空当前手势，
  松手即停止发送移动并清除待双击序列。

引擎按触控面的实际宽高计算左右侧边与底部的掌缘带。初始落在任一带内的孤立触摸只成为被拒绝的候选：之后的移动与抬起
都不产生指针移动、左键、双击、右键或滚动，也不播种双击；重复或取消的掌缘接触同样不留下任何动作。掌缘只拒绝孤立单指，
不会删去合法双指和弦的成员：其中一指甚至两指位于侧边或底部带内，只要第二指落下形成同一组，右键与二维滚动仍按普通规则
成立，先落下的掌缘指已移动超过容差则只失去右键资格而仍可加入滚动。左右各 24 点、底部 24 点是
`PalmRejectionConfiguration.standard` 中待真机握持调校的初值，不是跨设备的像素保证；未提供触控面尺寸的纯领域引擎不做
掌缘过滤，iOS 应用在布局后把视图实际尺寸交给输入层，并在暂停恢复后保留该尺寸。

效果在归属确定前不会泄漏：已在移动的单指拥有自己的触点，之后落下的手指只被忽略，原手指继续产生单指相对移动直到抬起，
不把该手势升级成右键、滚动或拖拽，余下接触也不产生点击或新动作。两指仍候选且未滚动时，第三指的落下把它接管为三指拖动候选，
以当前三指位置重设基准并清除双指点击资格与已缓冲的滚动样本，不产生半次右键；若两指已有一指抬起则第三指不能加入。
滚动一旦由两指移动成立，这两指就拥有该手势，后续手指既不改变成员也不换手势，
原始两指继续滚动直到全部抬起，随后按它们最后的速度进入惯性；额外接触在全部离开前阻止新触点重新开始。系统取消拥有中的
触点会直接结束未成立或已成立的手势并清除惯性，不补点击或按钮；已开始的三指拖动被参与者取消时产生一次拖拽结束以释放左键。
取消一个被忽略的额外手指则不会打断拥有中的单指移动、滚动或拖动。

双指在 0.15 秒内先后落指且两指都符合点击时限与移动容差时进入双指轻点候选；第一指在第二指落下前已开始
普通指针移动时，不会因回到原点附近而重新变为右键候选。轻点只在最后一指抬起后产生一次右键，不产生左键、
不播种双击、不留下拖拽。双指中任一指移动使各指超出容差或质心超出容差后进入二维滚动：按质心的屏幕位移
持续产生带符号的二维增量，默认增益为每点 2 像素。滚动期间不会产生指针移动或任何按键；先抬起一指即停止
接收该次滚动的后续位移，两指都离开后只可能进入惯性，不再补右键。

正常抬起时，若最后一次滚动距抬起不超过 0.1 秒，使用最近 0.1 秒的质心速度计算惯性：低于每秒 24 像素不启动，
高于每秒 6000 像素先按比例限幅，随后以每秒 5 的指数衰减率逐渐变慢，低于最低速度即停止。惯性只产生滚动效果，
由仅在有惯性时运行的 `CADisplayLink` 推进；新触点、取消、断连、退后台或打开设置会立即停止它。自然滚动默认开启，
屏幕位移（右、下为正）乘增益并按设置决定方向，这是唯一一次方向变换，实时滚动与惯性都经过同一语义出口。

三指拖动只由同一组尚未滚动的两指候选在第三指落下时形成。三指尚未越阈时若第四指落下，整个候选作废并抑制到所有接触离开；
越阈进入拖动后新落下的手指才被忽略且不改变成员。三指保持静止或在容差内抖动时只更新候选位置，
不产生左键、点击、右键、滚动、指针移动或惯性；任一参与指在越阈前抬起只作废候选，余下接触被抑制到全部离开，不补拖拽或点击。
三指质心相对落指后基准严格越过移动容差的那一刻才进入拖动，效果顺序固定为先 `.dragStarted` 再携带阈值前缓冲位移的
`.pointerMoved`；iOS 在这一刻发送拖拽开始并只触发一次中等强度触觉确认，阈值前不会提前反馈，触觉调用不抛错也不阻塞后续移动。
之后每次质心变化都按三指合成的相对位移驱动指针，速度按质心屏幕位移计算，复用单指的灵敏度与速度加速曲线且只缩放一次；
同一 UIKit 帧内多指同时间戳移动先合并为该帧的累计质心位移，再按整帧位移与耗时计算增益，不因只看首指的部分位移低估加速；
iPhone 不发送绝对触控坐标，Mac 不在接收端重复加速，只在当前光标位置保持左键并应用相对位移。

拖动开始后只有最初占有的三指决定成员与结束：新落下的手指即使移动、抬起或取消也不改变位移基准或提前松手。任意参与者正常抬起
或系统取消时立即产生且仅产生一次 `.dragEnded`，iOS 发送拖拽结束，Mac 释放左键。其余接触被忽略到全部离开，不能产生右键、
滚动、点击、新的指针移动或第二次释放；全部离开后下一枚新触点可正常开始单指点击或移动。
拖动中打开设置或显式清空当前手势同样立即产生一次结束并发送释放，返回后使用全新引擎，不恢复旧触点。异常断连的自动释放仍由后续切片扩展。

设置页只包含指针灵敏度、自然滚动和只读连接诊断。灵敏度范围 0.50×–1.50×，默认 1.00× 居中，只影响之后的单指
指针移动；自然滚动默认开启，关闭后相同手指位移产生相反内容方向。每次调整立即写入 `UserDefaults`，应用重开后
恢复，无效持久化值回退默认。诊断只显示当前状态、接收端、地址、协议/TLS/密码套件或公开密钥编号与错误摘要。
打开设置会立即暂停领域输入、停止惯性帧并清空触点映射；若当时正在拖动，先在仍连接的会话中发送拖拽结束释放左键。设置层覆盖全屏，其手势到不了触控面或网络。返回时以
最新偏好创建全新引擎再启用触控，进入设置前按住的触点即使继续移动或抬起也不会生效。

只在 `scenePhase == .active` 时发现和连接；进入 `inactive` 或 `background` 立即取消当前尝试/会话并停止发现，
回到前台重新开始发现、认证与心跳。退出后不会后台保持会话。

## 安全协议与状态机

详细选择、威胁模型与验证范围见 [安全说明](docs/security/01-secure-lan-psk.md)。

### 发现与端口

- Bonjour 类型为 `_shabby-touchpad._tcp`，域为 `local.`；TXT 仅编码 `v=1` 与 `kid=<32位小写hex>`。
  TXT 不携带 PSK 或端口。客户端使用解析后的 SRV 实际主机和端口，不硬编码或从 TXT 取端口。
- 接收端首选绑定 TCP `56767`，禁用本地端点复用，不抢占已有监听。若首选端口被占用，则取消首选监听并用系统分配的可用高位端口重试。
- 就绪后从 `NWListener.port` 读取真实端口，写入广播及状态/日志。Bonjour 重名时以 DNS-SD 实际实例名为准；安全关联使用解析到的端口、
  公开编号与协议版本。
- 同一接收端同时只保留一个活跃或握手中的通道；忙时新 TCP 连接立即取消。错误密钥或伪造客户端被拒后释放该槽位并继续等待。

### 传输与认证

- OpenSSL 4.1.1，标准 TLS 1.3 外部 PSK 回调；不自创握手或密码协议，不使用证书或明文升级。
- 版本严格限制 TLS 1.3；唯一套件 `TLS_AES_256_GCM_SHA384`；组 `X25519:P-256:P-384`，
  完成时强制存在 (EC)DHE 协商组；ALPN 仅 `shabby-touchpad/1`。
- PSK 固定 32 字节，由 `SSL_SESSION_set1_master_key` 交给 OpenSSL；公开 KeyID 作为 PSK identity。
  两端都必须持有同一 PSK 才能完成密钥调度与 Finished 校验，提供双向持钥认证、机密性、完整性与每次会话的前向保密。
- 禁止证书认证（完成时对端证书必须为空）、tickets、重协商、压缩、会话缓存与 0-RTT/early data。
- OpenSSL 错误队列被逐项分类；聚合后的首条 TLS record 头若为明文应用数据、错误 PSK、握手后密文篡改/重放和普通协议垃圾分别进入不同错误分类。
- 握手完成且应用层 hello 绑定双方 32 字节随机 nonce 后，状态才变为 `connected`。唯一允许的业务状态谓词是
  `isConnected` / `canSendApplicationData`；此前没有发送业务输入的路径。

### 认证心跳与重放防线

- TLS 之上的小帧格式为：4 字节大端总长度、1 字节版本、1 字节类型、8 字节大端序号、有限 payload，总帧不超过 256 字节。
  接收端严格检查长度、版本、类型与期望入站序号；重复、乱序、未知类型、畸形载荷都会终止会话。
- TLS 记录自身由 AEAD 序列号与认证标签抗篡改/重放，应用层 64 位严格递增序号作为第二层检查。
- 类型有 `clientHello`、`serverHello`、`ping`、`pong`、`pointerMove`、`leftClick`、`rightClick`、`scroll`、`dragStart` 与 `dragEnd`。
  双方连接成功后立即发送 `ping(0)`；
  之后无未决 ping 时每秒发送递增计数的新 ping，对端只能回显相同 8 字节计数的 `pong`。5 秒没有合法入站心跳或未决 ping 超时即失败；
  超时后不发送任何业务帧。`pointerMove`、`leftClick`、`rightClick`、`scroll`、`dragStart` 与 `dragEnd` 不刷新心跳活性。
- 仅已连接客户端可发送业务消息。`pointerMove` 与 `scroll` 的 payload 都是 16 字节大端 IEEE-754 双精度两轴分量，
  两者必须有限且绝对值不超过 `1_000_000`；方向为 UIKit 屏幕坐标（右、下为正）。`scroll` 的 `dx`、`dy` 已含增益、
  方向与时间积分，传输与接收端不再反转符号。`rightClick`、`dragStart` 与 `dragEnd` 必须空 payload，`leftClick` 只携带一或二点击次数。
  `dragStart`/`dragEnd` 只表示相对拖动左键的保持开始与释放，不携带坐标、按键或加速参数，每个合法帧只产生一次对应语义事件。
  服务端只在已认证且已连接的会话中接受它们并产生一次对应效果；
  客户端或非连接状态无法发送，错误方向、未知类型、畸形载荷、密文篡改与应用层重放都不会产生第二次移动。
- 领域层把浮点相对位移累计为整数像素，使用向正无穷取整的舍入余量保留亚像素移动；零位移或微小正负位移不会重复、
  反转或丢失。macOS 适配器为普通移动创建 `.mouseMoved`、写入相同符号的整数像素增量和零点击状态；接收端成功投递
  左键按下并保持后，适配器改把后续相对移动投递为 `.leftMouseDragged`（左键按钮编号、点击状态一），松键后恢复普通移动。
  两种移动都只改变当前光标的相对位置，在真实活动显示器范围内等待系统确认光标确实移动；没有按钮按下状态时不会产生点击或滚动。
- 接收端为移动与滚动分别保留亚像素累计器，正常点击、拖动开始与拖动结束等模式边界会清空余量。右键按顺序注入 `.rightMouseDown` 与
  `.rightMouseUp`，使用右键按钮编号并等待系统释放。滚动把整数像素 `dx`、`dy` 分别写入连续像素滚轮事件的水平与
  垂直轴（不再次叠加系统自然滚动偏好）。移动与左键已有的权限拒绝、授权恢复、运行时撤销、瞬态抬起重试与停止前
  释放规则同样覆盖右键；右键抬起失败时先补发释放，无法确认释放就阻断后续注入并报告原因，避免卡住按钮。拖拽开始时先校验注入
  可用性并投递一次 `.leftMouseDown(.single)`，随后相对移动在保持期间持续注入而不自动松键；拖动期间收到其他点击或滚动指令不切换模式。
  `.dragEnded` 只在确实持有拖动左键时投递一次 `.leftMouseUp(.single)`，释放失败立即重试，仍失败则进入可见的待释放状态由授权轮询继续重试。
  注入权限在拖动中被撤销时阻断移动，恢复后先释放旧左键；若手机尚未发送拖动结束，则丢弃其剩余拖动位移直到结束帧清除中断状态，
  不把同一拖动误当普通移动。若结束帧先于确认释放到达，接收端不再等待手机，但物理左键仍待释放时继续阻断普通输入，直到轮询确认抬起。
  正常拖动期间的授权轮询不会释放仍被持有的按钮，权限恢复时的释放若未确认也会继续轮询重试。

### 失败与重试分类

- 本地无凭据：`.notConfigured` / `credentialMissing`，不启动发现或连接。
- 内嵌配置缺失仍为未配置；文件过宽权限、不可读、格式或凭据长度无效为 `.failed(.configuration(...))`，不启动发现或连接。
- 发现有效编号但本地无匹配项：`.failed(.credentialMissing)`；损坏、不支持的 TXT 或协议/ALPN/应用层 hello 不匹配：`.protocolMismatch`。
- 错误 PSK 或服务端拒绝身份：`.authenticationFailed`；握手后密文被改或被重放：`.integrityFailure`。
- 握手前跨网络分片聚合的首条 TLS record 若为版本合理、长度受限的明文应用数据（`0x17`）：`.unauthenticatedApplicationData`；
  普通明文 HTTP、随机垃圾或畸形前缀：`.protocolMismatch` 或认证拒绝，绝不进入已连接。
- 发现并匹配后仅连接实际 SRV 端口。同一条线索认证/协议失败后停止自动重试，保持失败状态且不再发送任何数据；
  封锁按候选端点与公开编号分别记录，多个同编号但错误的接收端不会轮转重试或互相解锁；只有候选变化/消失、网络路径变化、
  应用重新回到前台或显式 `retry()` 才解除对应封锁。TCP 连接失败属于传输问题，不封锁安全认证；可尝试其他候选，
  或在全部可用替代仅暂时传输失败时保持“正在查找”并短退避重试，不冒充认证失败或卡在“正在认证”。

## 测试

测试使用真实 OpenSSL TLS 1.3 与真实本机 TCP 监听；只有发现源和时钟在确定性会话测试中可控，认证路径从未被 mock。

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyProtocol \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData -quiet build-for-testing
xcrun xctest DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

当前 125 个测试中 124 个默认执行并通过，1 个真实系统注入冒烟默认跳过：正确双向握手与心跳、错误凭证、分片/畸形前缀的未认证应用数据、
密文篡改、密文重放、伪造明文端点、心跳超时、TXT 编解码与畸形输入、凭证校验/脱敏/目录与文件权限、
缺密钥/无效配置/发现错误/DNS-SD 权限码分类、真实 TCP 通道上的错误 PSK 拒绝与后续成功连接、两个错误候选全部封锁不循环、
认证失败后的传输失败重试状态；纯手势引擎的轻点时限与位移边界、抖动抑制、普通双击序列、长按与第二击不拖拽、结束样本补发越界移动、倒退时间拒绝、单指只移动、
方向/幅度、容差与残留、起点不变性、速度加速与饱和、配置不变量、稳定触点身份与取消；掌缘左右/底部孤立候选无动作、掌缘内合法双指右键/滚动不丢成员、掌缘指先动后加入滚动、候选期第三指接管为三指拖动候选而第四指作废缓冲、已成立单指与滚动忽略额外指且余指阻止新动作、掌缘/未成立/已成立手势取消清理及取消额外指不打断拥有者、同时间戳同时落指；双指同步边界、轻点只产生
一次成对右键且不播种双击、单指移动后回落不误判右键、二维实时滚动、自然开关只在语义出口取反一次、惯性双轴
衰减/限幅/最低速度截断停止且不同帧率总位移一致、抬手前停住会稀释旧速度且永不产生点击、新触点与暂停停止惯性、恢复使用新灵敏度与方向并忽略旧触点、偏好默认值/
重启持久化/非法值回退、滚动配置不变量；指针与滚动亚像素累计无反转、无重复、不串轴；
`pointerMove`/`leftClick`/`rightClick`/`scroll` 的认证加密、角色/状态限制、非法值、畸形载荷、篡改与重放；记录替身注入端口的顺序、
零位移、分数余量、权限拒绝、授权恢复与运行时撤销后的可见状态；`leftClick` 的点击次数、角色/状态限制、畸形载荷、篡改与重放，
注入端口收到的移动、左键/右键按下与抬起、双轴滚动及模式切换顺序，按钮成对关系、抬起瞬态失败重试、释放失败时
阻止输入并在可用性恢复后先释放；真实 TLS/TCP 会话中右键与二维滚动恰好送达一次、接收端保留符号且自然方向只
反转一次。三指拖拽专项测试覆盖：静止或容差内抖动不产生左键、点击、右键、滚动、移动或惯性；严格越阈先开始再携带
阈值前缓冲位移；掌缘带内成员保留、双指旧缓冲不泄漏、新三指停止惯性；原有任一指正常抬起或取消只结束并释放一次，
余指与新加入手指不移动、不提前释放、不产生其他动作；越阈前第四指否决候选并抑制到全部离开；拖动继续沿用与单指
相同的灵敏度/加速且只缩放一次，同帧同时间戳的多指位移先合并再按整帧速度加速；拖动中暂停或显式取消返回一次结束，
恢复后新触点可正常点击。真实认证加密会话验证 `dragStart`→相对移动→`dragEnd` 恰好有序送达一次及角色/状态限制；
真实 TLS/TCP 注入端口验证按下后相对移动期间左键保持、最后恰一次抬起，释放瞬态失败重试，权限撤销阻断、恢复先释放，
恢复释放持续失败由轮询继续重试，结束帧早于延迟释放成功到达也不会吞掉之后的普通移动。
OpenSSL 静态归档的旧平台构建告警可能在链接时出现，不代表测试失败。
某些受管终端上 `xcodebuild test` 自身会遇到 PTY 初始化错误；上述 `build-for-testing` + `xcrun xctest` 是已验证路径。

保留的薄冒烟测试默认跳过，显式开启后需要宿主进程已获得辅助功能与事件投递权限，会真实注入 ±2 像素相对移动并恢复光标位置：

```bash
SHABBY_RUN_MAC_POINTER_SMOKE=1 xcrun xctest \
  -XCTest ShabbyProtocolTests.MacPointerInjectionSmokeTests \
  build/DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

工单 01/02 的基线记录显示，真实 iPhone 12 的签名构建已经安装并启动，且与当前 Mac 上的真实接收端完成 Bonjour 发现、
TLS 1.3 双向 PSK 认证并保持连接；物理触摸拖动真实光标的端到端验收仍需在已授权设备上由人工用手指完成。
`devicectl` 不提供物理触摸注入，临时 XCUITest runner 也因本机没有可用于新 runner App ID 的配置描述文件而未能上机。
工单 04 完成了双指右键、二维滚动、惯性、偏好与暂停语义、真实 TLS/TCP 接收端注入端口和两端构建验证；本机 AppKit
事件探针确认同参数连续像素滚轮事件的垂直/水平轴映射及内容方向。模拟器构建已安装、启动并与真实接收端显示“已连接”。
本轮没有执行物理 iPhone 手指的双指右键、双轴滚动/惯性与设置重启人工验收，也没有把模拟器或逻辑测试结果当作
该项真机验收通过；右键菜单是否在目标 App 实际弹出、网页或长文档实际滚动幅度仍须在已授权设备上人工确认。
工单 05 完成了左右/底部掌缘候选、掌缘成员保留、单指/滚动所有权、额外手指隔离与取消清理的合成触点验证，iOS 已接入布局后的实际触控面尺寸。模拟器与真机签名构建成功，更新后的真机签名应用已安装并在已连接的 iPhone 12 上启动。本轮无法由自动工具代替物理握持，因此真机正常握持不误触、靠边双指手势手感及左右/底部各 24 点的初始调校值仍未人工验收；这些调校值不声明为跨设备保证。
工单 06 完成了三指拖动的纯手势状态机、真实认证会话拖拽边界、Mac 左键保持与拖放事件适配、iOS 单次触觉确认及暂停释放的自动化验证，Mac、iOS 模拟器与物理 iPhone 签名构建均成功。自动工具不能代替物理手指，本轮没有在真实 iPhone 12 上人工验收三指拖动真实窗口/跨文本选择、松手释放手感，以及未越阈三指触碰、单击、双击或双指操作在目标 App 中不会误拖拽；该项真机验收仍未完成。

真实基线、物理 iPhone 12 的真机连接与限制见 [证据记录](docs/evidence/01-secure-lan-session.md)。
