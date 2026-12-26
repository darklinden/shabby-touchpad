# 09 预置密钥轮换证据：明确预置、真实认证与定向停用

记录日期：2026-12-26（本机 PST）。本记录把真实 OpenSSL/TLS 回环集成测试、脚本与构建结果、实际 Mac 进程和 iOS 模拟器进程的基线分开列出。
本轮没有在物理 iPhone 12 上用真实手指验收触摸、拖拽释放手感或物理无线干扰；基线使用 iPhone 16 的 iOS 18.6 模拟器，实际 Mac 网络可达但不等同于物理真机验收。

## 1. 实现与验证边界

- TLS 握手、PSK 回调、Finished 与密文均走真实 OpenSSL 4.1.1 TLS 1.3；多凭据没有测试替身。
- 除实际进程基线外，新增 `KeyRingRotationTests` 通过本机回环 TCP 驱动真实 `ReceiverServer`、`TouchpadClient`、`TouchpadSession` 和 `SessionChannel`。
  发现源、指针注入端口可记录，释放和其他协议状态机不替换。实际 TLS 服务端持有真实配置的条目；录制注入器记录左键按下及唯一成功抬起。
- 现有默认部署文件没有被读取、打印或用于本轮基线。基线显式传入 `tmp/` 下的隔离目标，并只在构建临时旧/新模拟器安装包时临时替换被 Git 忽略的私有资源；
  原始资源有权限保留的备份并在结束后恢复。临时凭据、产物和截图均不提交；下面只列公开密钥编号及公开状态/日志。

## 2. 自动化回归

先构建再执行完整套件：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyProtocol \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -quiet build-for-testing
xcrun xctest build/DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

最终结果：`build-for-testing` 退出 0；共执行 **170** 项，**169 通过、0 失败、1 项默认跳过**。
跳过项仅为需要显式 `SHABBY_RUN_MAC_POINTER_SMOKE=1` 与辅助功能授权的系统注入薄冒烟。本轮没有运行该真实系统注入冒烟。

`KeyRingRotationTests` **16/16 通过**（含脚本子进程），`LifecycleFailSafeTests` 8/8、`ClientConnectorTests` 和 `SecuritySessionTests` 回归通过：

| 测试 | 实际断言与路径 |
| --- | --- |
| `testServerSelectsTheAuthenticatedEnabledCredentialByAdvertisedIdentity` | 服务端同时启用同部署的多个条目，按客户端提交的 identity 使用对应真实 PSK，TLS 与应用层会话绑定到实际条目。 |
| `testForgedKnownIdentityNeverAuthenticatesUsingAnotherEnabledCredential` | 服务端直接收到已知 identity 却使用另一条 PSK；真实 OpenSSL 拒绝，不尝试另一启用引脚。 |
| `testUnknownAdvertisedKeyFailsWithoutTryingPresetKeysOrTrustingFirstSeenKey` | 未知广播编号在客户端明确报缺少该编号，不拨 TCP/TLS，不猜钥，服务端没有连接；之后预置编号出现才真实认证。 |
| `testForgedKnownAdvertisementFailsRealAuthenticationWithoutTryingOtherPresetKey` | 广播主钥编号但服务端主条密钥不匹配，同时真实启用另一条目；客户端仅提交主条错误 PSK，真实认证失败，另一正确预置不被轮试。 |
| `testSeveralReceiversEachAuthenticateAgainstTheMatchingPresetEntry` | 两台独立真实服务端各自启用匹配条目；同一客户端明确预置两把，可按各自广播编号分别完成真实 TLS 认证。 |
| `testSeveralExplicitPresetsFollowTheServiceSwitchAfterEarlierAdvertisementFails` | 客户端预置两把，先对伪造主条认证失败；服务端真实切到广播另一预置新条后，发现快照仅剩新线索，更新手机自动连接新编号且没有输入残留。 |
| `testPresetMatchingUsesLatestAdvertisedSwitchWhileEarlierAuthenticationIsStillInFlight` | 客户端开始真实认证旧广播条目时立即收到切到另一预置编号的新快照；旧尝试失败后自动采用最新快照认证新编号并连接，不被旧失败锁永久卡住。 |
| `testAuthenticationLockIgnoresNewSameKeyEndpointAfterTransientEmptySnapshotUntilExplicitRetry` | 同编号第一次真实认证失败后，即使短暂空快照再出现同编号的另一真实端口也不自动连接或注入；显式 `retry()` 后才尝试该新端点并被真实拒绝。 |
| `testLiveRotationRequiresNewPhoneAfterRetiringOldKeyAndReleasesHeldButtonOnce` | 真实 TLS/TCP 活动拖动中切换广播新钥：仍启用的旧钥会话继续、注入器不误松手；停用旧钥后终止旧会话并恰好释放一次，旧客户端本身进入认证失败且不再已连接，旧安装包以旧钥的新尝试真实 TLS 被拒；保留新旧条目的更新客户端继续以新钥连接。 |
| `testDeactivatingUnusedEnabledKeyDoesNotInterruptTheOtherKeysSession` | 停用未用于当前会话的条目不会终止当前会话；移除最后一项的请求返回失败，原会话继续正常注入。 |
| `testDeactivatingUnusedKeyDoesNotInterruptAnotherEnabledKeysHandshake` | 在真实 TLS 握手进行中停用未用于该握手的一把钥匙，仍启用条目与客户端的握手继续完成、认证编号正确且随后可正常注入移动。 |
| `testDeactivationRejectsAnInProgressHandshakeAuthenticatedAsTheRemovedKey` | 在真实 TLS 握手中停用其最终认证的条目，握手完成时接收端拒绝认证，不发布已连接、不执行后续输入，广播只指向仍启用的另一编号。 |
| `testDefaultProvisioningStillCreatesOneExplicitEntryPerTarget` | 默认脚本仍仅生成一把随机钥，Mac JSON 与 iOS plist 公共编号、二进制秘密一致，权限 `0600`/Mac 目录 `0700`，输出无 PSK；无 `--force` 拒绝覆盖。 |
| `testRotateRetainsExplicitEntriesAndDeactivateRetiresOnlyNamedKey` | `--rotate` 只新增一项并切 `activeKeyID`，保留旧密钥值与显式条目到两个目标；排除不存在的编号不改文件，`--deactivate` 仅移除指定旧条；拒绝移除最后一项，输出及脱敏文档均无原始 PSK/base64。 |
| `testRotateRefusesMissingTargetsWithoutCreatingPartialDeployment` | 无现有目标的 `--rotate` 与空 `--deactivate=` 都失败且不创建半份部署。 |
| `testProvisioningRejectsMalformedExistingCredentialsWithoutPartialUpdate` | 既有条目不是合法 32 字节 base64 密钥时，`--rotate` 与 `--deactivate` 都拒绝，Mac 文件字节不变、不创建 iOS 目标，错误输出不含该无效值。 |

上述四项锁竞态、广播切换和停用握手的回归测试先加入再修正。其中锁竞态、空快照后新端点、停用无关钥匙三项在旧实现上真实失败：
旧实现在旧认证收尾后卡在失败、把空快照后的失败状态改为查找并自动连接同编号新端口、停用无关钥匙时中断另一把钥匙的握手。
被移除钥匙认证中的握手回归在旧实现上因保守提前终止而碰巧通过，新实现改为让握手套用旧快照继续，并在发布连接前按最新配置拒绝它；
该回归确认这条替代路径仍没有已连接状态或注入。修正后四项均通过，且原有同编号多候选各尝试一次、失败锁与混乱网络回归保持通过。

`DiscoveryAndCredentialTests/testCredentialDescriptionsNeverExposeSecretMaterial` 同时覆盖多密钥 `CredentialSet` 与 `CredentialDocument` 的 `description`/`debugDescription`：
只出现公开编号及 `<redacted>`，不包含两把密钥的 base64 或字节内容。

## 3. 应用接线与最终构建

Mac 控制器在成功启动后每 0.5 秒以同一 `ReceiverCredentialStore` 读取配置；值与上次成功加载的 `CredentialSet` 不同则原地调用 `ReceiverServer.updateCredentials`，
不重建监听、不重启旧会话。暂时读到缺失或畸形文件只记录一次拒绝并保留上一次有效配置，不改变当前服务。成功停止/退出时取消定时器。

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadMac \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -quiet build CODE_SIGNING_ALLOWED=NO
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadIOS \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData \
  -quiet build CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
```

结果：两端构建退出 0。最终 Mac 源文件无编译/链接诊断；iOS 模拟器构建链接成功，其日志仍包含仓库既有的警告与旧 OpenSSL 静态对象的平台版本告警。
模拟器构建不是新的物理 iPhone 签名安装证据。

## 4. 实际进程的旧钥到新钥可观察基线

环境：本机 macOS arm64、真实 Mac 应用可执行文件、真实 Bonjour `_shabby-touchpad._tcp` 发现、真实 TCP 监听与实际 OpenSSL TLS 1.3。
Mac 进程以隔离的 `HOME`/`CFFIXED_USER_HOME` 启动；首次部署为单个公开编号 `K0 = 4c8d76559617a8087d1e5bf9590d267b`，随后显式轮换生成 `K1 = 93fde8df6785cd60b37a2d7693528c68`。
因原接收端进程占用首选端口，隔离接收端实际在 `52970` 广播；本节未连接、停止或更改原有接收端/物理设备。

1. **部署并认证旧安装包。** 对隔离的 Mac JSON 与 iOS plist 执行默认提供；两个目标实际只含 `K0`。用该私有资源构建并安装模拟器安装包，
   检查产物内嵌公开编号只有 `K0` 后启动隔离 Mac 与模拟器 app。模拟器公开日志：

   ```text
   [client] searching via Bonjour _shabby-touchpad._tcp
   [client] discovered receiver Shabby Touchpad 4c8d7655 at …:52970 protocol 1 key id 4c8d76559617a8087d1e5bf9590d267b; authenticating
   [client] connected to Shabby Touchpad 4c8d7655 with TLSv1.3 TLS_AES_256_GCM_SHA384, protocol 1, key id 4c8d76559617a8087d1e5bf9590d267b
   ```

   Mac 真实进程日志出现 `connected using TLS 1.3 PSK, cipher TLS_AES_256_GCM_SHA384, protocol 1`；模拟器截图显示绿色“已连接”、`TLSv1.3 · v1` 和该隔离服务名。

2. **运行中显式轮换，不替换监听进程。** 保持旧模拟器会话，运行 `scripts/provision.sh --rotate` 指向隔离两目标。脚本只输出新的公开编号和更新路径，
   两目标公开条目均为 `[K0, K1]`、`activeKeyID = K1`。约 2 秒内 Mac 进程实际记录：

   ```text
   [receiver] credential configuration updated: advertising key id 93fde8df6785cd60b37a2d7693528c68, enabled 2 credential(s)
   ```

   不重启 Mac 进程，旧会话在轮换后仍保持；在旧 app 未被终止前未出现新的连接成功。

3. **重新安装更新手机并实际用新钥认证。** 将轮换后的私有资源复制进临时构建输入，重建模拟器安装包并确认产物内嵌公开条目 `[K0, K1]`、优先 `K1`。
   终止旧模拟器会话后安装并启动更新 app，使用 `SIMCTL_CHILD_NSUnbufferedIO=YES` 保留真实 stdout：

   ```text
   [client] discovered receiver Shabby Touchpad 4c8d7655 at …:52970 protocol 1 key id 93fde8df6785cd60b37a2d7693528c68; authenticating
   [client] connected to Shabby Touchpad 4c8d7655 with TLSv1.3 TLS_AES_256_GCM_SHA384, protocol 1, key id 93fde8df6785cd60b37a2d7693528c68
   ```

   Mac 日志上一会话先 `client transport closed`，随后重新 `connected using TLS 1.3 PSK…`。这与实际 `K1` PSK 握手及服务端选中条目的自动化交叉印证，
   不是仅凭客户端展示广播编号推断成功。

4. **不重启接收端停用旧钥，另一启用会话继续。** 保持更新 app 连接，运行 `scripts/provision.sh --deactivate K0` 指向隔离两目标。
   两目标公开条目只剩 `[K1]`、优先 `K1`；Mac 进程记录：

   ```text
   [receiver] credential configuration updated: advertising key id 93fde8df6785cd60b37a2d7693528c68, enabled 1 credential(s)
   ```

   此后没有发出认证失败或终止决定；等过多个轮询周期，更新的 app 日志仍无失败。直到显式终止该 app，Mac 才记录该连接的 `client transport closed`，
   证明停用 `K0` 没有打断以仍启用 `K1` 认证的会话。

5. **保留的旧安装包在停用后重连失败。** 重新安装步骤 1 保留下来的旧安装包（内嵌公开条目只有已停用 `K0`，不是伪造编号的测试替身），启动后模拟器公开日志为：

   ```text
   [client] searching via Bonjour _shabby-touchpad._tcp
   [client] receiver Shabby Touchpad 4c8d7655 advertises key id 93fde8df6785cd60b37a2d7693528c68, which is not preset
   ```

   模拟器界面实际显示橙色“未找到匹配密钥”。Mac 进程在此次旧 app 启动后没有新增 `connected` 或认证尝试记录，保持只显示上一更新会话终止的 `client transport closed`。
   旧 app 没有猜钥、向服务端请求密钥或尝试其它预置。隔离进程与模拟器随后停止，模拟器恢复启动前关闭状态，原始私有资源恢复，临时文件不提交。

## 5. 未由本轮真机手工覆盖的部分

- 实际进程基线覆盖了更新后手机连接新钥、旧安装包停止认证以及停用旧钥不打断另一启用会话。由于接收端只有一个活动输入槽，更新 app 连接时旧会话已先正常终止；
  停用正用于活动旧会话时的强制终止、左键补齐释放、新认证被拒与更新客户端续连由第 2 节真实 TLS/TCP 自动化覆盖，没有声称在物理 iPhone 上人工做到拖拽中停用。
- 实际进程基线在独立复核后的认证锁竞态、空快照同编号新端点与停用握手守卫补强之前运行；这些补强由最终代码的全量自动化与最终两端构建复验，
  没有重跑整套模拟器截图基线，也不把早先进程观察当作新竞态分支的真机证据。
- 没有向实际 Mac 辅助功能端口自动注入触摸或验证真实鼠标没有粘滞；录制注入器只用于自动化。物理 iPhone 12 的签名安装、真实触控与手感验收仍未完成。
