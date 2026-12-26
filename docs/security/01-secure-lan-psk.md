# 01 安全设计：TLS 1.3 外部 PSK 与认证心跳

## 目的与信任模型

第一阶段只建立“这台 iPhone 与这台 Mac 已互相持有同一部署密钥并可保持会话”的起点。部署者运行一次
`scripts/provision.sh`，得到随机 256 位 PSK 与独立、非秘密的 32 位十六进制 KeyID。第二台设备没有
预设密钥时无法通过认证。

PSK 同时注入 Mac 配置和手机 app bundle。它是部署内共享秘密，不是逐设备长期身份：

- 能读取安装包或设备的持有者可提取 PSK，之后可克隆凭证、冒充客户端或冒充接收端。
- 协议不证明“这是哪一台特定 iPhone”，只证明对端完成了持有 PSK 的 TLS 1.3 密钥调度。
- 没有远程证明、抗提取硬件密钥、逐设备吊销列表或密钥轮换历史。`scripts/provision.sh --force` 是整组替换：
  生成新随机密钥与新编号并覆盖部署目标，旧客户端随即失效；必须重新安装手机 app 并重启 Mac 接收端。
- 使用范围是可信个人局域网。TLS 保护传输内容，但无法阻止已取得本地秘密或完全控制端点的人。

公开的 KeyID、服务实例名、协议版本与端口不是认证依据，只用于发现和选择本地预设凭据。

## 选择的标准与库

采用 OpenSSL **4.1.1** 的标准 TLS 1.3 external pre-shared key 接口，而不是 Apple Network/Security 的私有 PSK 扩展或自写握手。
源码来自 OpenSSL 官方发布包，`scripts/bootstrap-openssl.sh` 固定 SHA-256 并构建为静态 XCFramework；
仓库不包含运行时下载或外部 TLS 服务依赖。

C 封装只调用公开的 `SSL_CTX_set_psk_use_session_callback` 与 `SSL_CTX_set_psk_find_session_callback`：
客户端 callback 用 `SSL_SESSION_set1_master_key` 提供 32 字节密钥并指定 TLS 1.3 套件；服务端 callback 常量时间比较公开 identity，
仅在匹配时返回使用同一配置密钥的会话。密钥只存在进程内存与受限配置中，清理连接时 `OPENSSL_cleanse` 密钥及封装状态。

### 强制参数

- `TLS_client_method` / `TLS_server_method`，最小与最大版本均为 TLS 1.3。
- 唯一密码套件 `TLS_AES_256_GCM_SHA384`；双方完成后再次检查协商套件名称。
- 支持组顺序 `X25519:P-256:P-384`；TLS 完成后 `SSL_get_negotiated_group` 必须非零，强制使用 (EC)DHE，
  不采用纯静态 PSK 密钥交换。每次会话 ephemeral key shares 提供前向保密。
- 唯一 ALPN `shabby-touchpad/1`；服务端选择回调必须找到精确重叠，完成后再次比较实际选择。
- 未配置任何证书、CA 或证书验证模式；完成后 `SSL_get1_peer_certificate` 必须为 NULL，因此不会回退到证书认证。
- 关闭 tickets、会话缓存、重协商、压缩、early data；ticket 数量与 maximum early data 都为 0。
- 使用内存 BIO pair，由 `SecureSession` 驱动握手和记录读写；没有明文网络阶段，也不把“已启动握手”当作已连接。

TLS 1.3 的 PSK binder 与 Finished 使两侧都证明持有同一 PSK；错误 PSK 在任一方进入业务协商前就被 OpenSSL 拒绝。

### 错误分类

封装逐项读取 OpenSSL 错误队列，而不是只看最后一个外层错误。握手前认证失败映射 `.authenticationFailed`；
握手后 AEAD/MAC 校验失败映射 `.integrityFailure`；版本、ALPN、消息顺序或未知握手错误映射
`.protocolMismatch`/`.authenticationFailed`。`SecureSession` 在 TLS 尚未完成时先聚合首条 TLS record 的 5 字节头：
版本合理、长度受限且类型为 `0x17`（应用数据）时直接报 `.unauthenticatedApplicationData`，不交给业务层；
分片到达的同一记录得到相同分类。畸形前缀被明确拒绝为协议/认证错误。合法 TLS 1.3 加密握手记录也用外层类型 `0x17`，
所以观察到首条合理明文握手记录后不再把后续外层记录当作未认证明文；真正的认证仍由 OpenSSL 的 PSK/Finished/AEAD 完成。
诊断字符串只来自 OpenSSL reason string，不含 PSK 或派生密钥。

## 域名层绑定与心跳

TLS 认证后仍有一个极小的应用协议，用于连接验证心跳、相对指针移动与左键点击，不接受其他类型的用户输入：

1. 客户端发送 `clientHello`：KeyID 长度/ASCII 与 32 字节 CSPRNG client nonce。
2. 服务端要求 identity 与自身公开 KeyID 相等，生成独立 32 字节 CSPRNG server nonce，回显 client nonce 并发送 `serverHello`。
3. 客户端验证 KeyID、自己的 client nonce 与 server nonce；成功后才进入 `connected`，立即发送 `ping(0)`。
4. 此后只允许 `ping`、`pong` 与客户端到服务端的 `pointerMove`、`leftClick`。心跳 payload 必须是 8 字节大端计数；pong 必须匹配唯一未决 ping。无未决 ping 时每秒发起下一个，5 秒无合法入站或未决 ping 超时则关闭会话。
5. 只有 `connected` 状态的客户端角色可发出 `pointerMove`；payload 恰为 16 字节，即两个大端 IEEE-754 双精度 `dx`、`dy`，必须有限且绝对值不超过 `1_000_000`。服务端角色无法发出它，客户端或非连接状态收到它、任一方向收到畸形/非有限/超界载荷都会终止会话。合法入站 `pointerMove` 只产生一次 `pointerMoved` 效果，不刷新心跳活性。
6. 只有 `connected` 状态的客户端角色可发出 `leftClick`；payload 恰为 1 字节，仅允许 `1`（单击）或 `2`（双击第二击）。服务端角色、非连接状态、其他字节值或错误长度都会终止会话。合法入站 `leftClick` 只产生一次 `leftClick` 语义事件，不刷新心跳活性。

帧格式：4 字节大端总长度（含 10 字节 header）+ 1 字节版本 + 1 字节类型 + 8 字节大端序号 + payload，总长度 10…256 字节。
入站序号必须严格等于期望值；每处理一个合法帧才递增。重放、乱序、未知类型、错误版本、畸形载荷均失败。
TLS 记录层 AEAD 抗密文篡改/重放是主要密码边界；应用层序号与类型状态机是额外的 fail-closed 防线，不替代 TLS。

连接成功状态是唯一 `canSendApplicationData == true` 的状态，也是客户端唯一能调用 `sendPointerMove`、`sendLeftClick` 的状态。
接收端只把已认证会话产生的 `pointerMoved` 与 `leftClick` 交给注入端口，由纯领域层累计为整数像素后调用系统适配器。
每个已接收的 `leftClick(n)` 都在指针移动边界上清空亚像素余量，并以相同 `clickState = n` 先调用左键按下、再调用左键抬起；
若抬起抛错会立即重试一次安全释放。重试成功则点击仍成对且继续；重试失败则保留待释放左键、转成可见的“指针注入不可用”并阻止后续移动与点击，
待权限或注入器恢复后先释放该左键再恢复输入，停止接收端前也会尝试释放。适配器在左键抬起后确认系统按钮状态已释放，未确认则按注入拒绝处理，
因此不会把一次点击变成保持左键或拖拽。
macOS 适配器在每次注入前检查辅助功能与事件投递权限，只投递相对 `.mouseMoved` 事件且点击计数为零，
在活动显示器范围内确认光标确实移动；对点击只投递成对的 `.leftMouseDown` / `.leftMouseUp`，两者位于当前光标位置并携带相同点击次数。
权限不足、事件创建失败或系统拒绝移动都会转为可见的“指针注入不可用”状态并停止注入。
心跳只影响会话保活，不触发任何光标或触控事件。本阶段没有滚动、拖拽或其他用户数据效果；单指点击或第二击都不能保持左键。

## 发现与重试边界

Bonjour 公告是未认证线索。TXTs 仅含 `v=1` 与 `kid=<hex>`，SRV 提供真实端口。客户端只采用解析后的端口，本地按公开 KeyID 选择预设凭据，
仍必须通过完整 TLS 1.3 认证。损坏公告、不支持版本或不匹配协商映射为协议/缺少密钥错误。

服务端认证失败后立即释放唯一活动槽位，认证失败不会变成 connected。客户端以“解析主机、实际端口、公开编号”为指纹分别记录安全封锁：
一条候选认证/协议失败后不自动重试；若存在另一条未封锁候选可以检查它，但它的安全失败会新增封锁而不是覆盖旧项。
全部候选都失败后稳定显示失败，不会在两个同编号的错误接收端之间轮转，也不会因显式 `retry` 以外的流量循环解除封锁。
候选消失/变化、网络路径变化、应用重新回到前台或显式重试才清除对应封锁。TCP 不可达/中断属于传输层，不计入安全封锁；
客户端尝试未封锁的其他候选，若剩下的仅有暂时传输失败的候选则显示查找并在 2 秒退避后重试，不冒充认证失败或停在“正在认证”。
通道在任意时刻最多挂起一个 `receive`；每次回调、发送完成与 250 ms tick 都经同一 `receivePending` 状态收敛，不累积请求。

## 已知边界

- 本阶段提供单指相对移动、左键单击与普通双击，并保持长按、第二击保持或移动不进入拖拽；不提供滚动、拖拽、配对界面、证书固定、独立设备身份或正式渗透测试报告。
- 自动测试以真实 OpenSSL 与真实本机 TCP 监听覆盖认证状态机、角色限制、指针帧认证加密、篡改/重放拒绝与注入端口记录替身；
  真实系统适配器另有默认跳过的薄冒烟。模拟器、真实 Mac 与物理 iPhone 12 / iOS 18.7.1 的
  Bonjour/实际端口/TLS 1.3 连接证据见证据文档。真机使用 Xcode 已登录个人团队签名并注入正式部署资源；
  物理触摸移动、点击、双击与长按的端到端操作需人工用手指在已授权设备上完成，不能由协议或注入替身测试代替。
- `xcodebuild` 的链接器可能对部分旧 OpenSSL 对象打印平台版本告警；实际测试与 app 构建均链接当前 SDK 且执行通过。
