# 08 生命周期安全释放证据：停发、恰释放一次、恢复不重播

记录日期：2026-12-26（本机 PST）。本记录区分已执行的自动化与构建结果、未执行的真机人工验收；不把注入器替身、模拟旋转或本机回环 TCP 当作物理无线网络、真实锁屏或 iPhone 12 手感通过。

## 1. 验证对象与证据边界

- 协议测试中的握手、认证与业务帧使用真实 OpenSSL 4.1.1 TLS 1.3 外部 PSK、真实 `SecureSession` 与真实 `SessionChannel`。
- 新增 `LifecycleFailSafeTests` 通过本机回环 TCP 连接真实 `ReceiverServer` 与 `TouchpadClient`，只替换 Bonjour 发现源、网络路径监视器与注入端口为可记录替身；生命周期事件直接交给生产 `TouchpadSession`。
- `RecordingPointerInjector` 记录所有尝试注入的命令、实际成功命令及临时失败；测试核对唯一一次成功左键抬起，而不仅核对最终状态。
- 既有 `ReceiverInjectionTests` 中真实 TLS 1.3 会话与注入假时钟的心跳超时测试仍通过；本轮新增用例也使用真实回环 TCP，但释放轮询本身仍由接收端真实 200 ms 定时器驱动，没有把回环测试描述为物理断网。
- `TouchpadSession` 是 iOS 应用实际使用的协调层；iOS 的 SwiftUI/UIKit 生命周期通知、旋转、设置、触控与惯性帧均调用该层。本轮没有运行真机 UI 自动化或人工手指验收。

## 2. 生命周期端到端回归

执行：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyProtocol \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData \
  -quiet build-for-testing
xcrun xctest -XCTest ShabbyProtocolTests.LifecycleFailSafeTests \
  build/DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

结果：`LifecycleFailSafeTests` 8 项全部通过，0 失败。各场景的三指拖动均由生产手势引擎接受合成触点产生，经协调器、客户端、真实 TLS/TCP 到达接收端注入端口。该组是真实回环 I/O 集成测试，使用短轮询等待异步送达，并将传输重试退避注入为 80 ms；逻辑超时、假时钟推进与心跳释放的确定性覆盖仍由下表之外的既有 `ReceiverInjectionTests` 假时钟用例承担。

| 测试 | 实际验证 |
| --- | --- |
| `testRotationDuringDragReleasesOnceResetsGestureAndNeedsFreshTouch` | 拖动中旋转由仍连接的客户端发送一次拖拽结束，注入端口只多一次成功抬起；重复旋转不再发送；旧指后续移动、抬起全部无效；新的落指才产生下一次点击。 |
| `testOpeningSettingsReleasesDragPausesAllInputAndNeedsFreshTouchAfterClosing` | 打开设置立即结束并释放一次；设置期间旧指、新落指、移动与抬起均无效果且不重复释放；关闭后旧触点仍被忽略，新落指才产生输入。 |
| `testInterruptionBackgroundAndTerminationForgetGestureAndReconnectCleanly` | interruption（锁屏/来电等统一入口）、background、termination 分别验证：不依赖手机发送拖拽结束，本地先生效；传输取消使接收端恰好释放一次；重复事件及断连期间输入无效果；回到前台重启发现并重连，旧移动、旧抬起与断连期间新触点不进入新会话，新落指有效。 |
| `testNetworkLossStopsSendingReleasesAndRestorationRebrowsesWithoutOldInput` | 假路径离线后取消旧通道、停止广播发现、进入网络不可用并清空手势；接收端释放一次并记录传输关闭。恢复上线但尚无新发现结果时不会偷偷使用旧快照；刷新后重启发现且重新认证，旧输入不重播，只有新落指生效。 |
| `testTransientTransportFailureRebrowsesThenRetriesWithoutReplayingOldInput` | 接收端短暂停止后仍可重新启动；客户端看到传输失败时重启 Bonjour（发现源 start/stop 次数增加），保持 searching 并退避重试。恢复发现与接收端后自动重连，旧拖动与新会话之间的移动、抬起均不注入；新落指有效。 |
| `testAuthenticationFailureStaysLockedAcrossDiscoveryAndNetworkChangesUntilExplicitRetry` | 客户端预置同一公开编号的错误密钥与另一把编号不同的有效密钥，接收端只认前者编号的正确密钥。认证被拒后重复广播同一候选、网络离线再恢复、网络恢复后再次广播均不重启认证或改用另一把密钥；接收端只有一次认证失败记录。只有显式 `retry()` 才重新尝试同一候选并再次被拒，仍不切换密钥或重启发现；注入端口为空。 |
| `testAuthenticationFailureDoesNotFallThroughToAnotherPresetCredential` | 同时发现两个真实接收端：第一个广播主密钥编号但客户端只持有错误主密钥，第二个广播另一编号且客户端确实持有能正确认证它的密钥。按顺序先尝试第一个并被拒后，即使第二个候选匹配另一把有效预置密钥也不自动连接；第二个接收端从未记录连接或认证失败，两端注入端口均为空。 |
| `testStoppingWithFailedReleaseRetainsHeldButtonAndRetriesUntilSuccessfulOnce` | 拖动中令左键抬起失败后主动停止：返回 `false`，状态为 stopped、广播和连接记录清空，但注入可用性保留失败原因且只有按下与尝试失败抬起，没有成功抬起。再次停止仍为失败并只增加失败尝试；恢复后停止成功并只成功抬起一次，状态恢复为 stopped/可用；之后重复停止不再注入。 |

## 3. 注入失败与释放路径

`ReceiverInjectionTests` 中原有的真实 TLS 会话、假时钟心跳超时、权限撤销/恢复、释放瞬态失败重试持续通过；本轮新增：

- `testDragMotionInjectionFailureImmediatelyReleasesHeldLeftButton`：活动拖动中的指针移动失败后立即尝试抬起并停止后续移动；错误在拖动结束前持续可见，结束帧到达后恢复可用且不重复抬起，随后普通移动继续。
- `testDragMotionFailureAlsoFailsReleaseAndRetriesUntilSuccessfulOnce`：移动失败且立即释放也失败时保留待释放按钮；授权轮询重试至唯一一次成功抬起，迟到结束帧不再释放第二次，最终恢复 connected。

## 4. 应用接线与构建

Mac：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadMac \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData \
  -quiet build CODE_SIGNING_ALLOWED=NO
```

结果：构建成功。`ReceiverController` 的菜单文案将等待、已连接、认证错误、连接断开、权限/注入错误与停止分开；注入错误和最近一次会话错误可同时显示。退出按钮和 `applicationShouldTerminate` 都先调用同步 `shutdown()`：只有接收端确认无待释放按钮才允许终止；失败时保留服务实例、显示“停止时按键释放失败”并允许再次重试释放。

iOS：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyTouchpadIOS \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData \
  -quiet build CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
```

结果：arm64 iOS Simulator 构建成功。应用用 `TouchpadSession` 持有客户端与输入引擎；`scenePhase`、`willResignActive`、`didEnterBackground`、`willTerminate`、旋转过渡、设置页开关、触控批次和惯性帧均通过该层。旧引擎与显示状态不再绕过协调器直接向客户端发送效果。`viewWillTransition` 取消手势后更新新尺寸，返回时以新布局与原偏好建立全新引擎。

上述两端构建只验证编译链接；未生成新的真机安装证据。

## 5. 完整回归

```bash
xcrun xctest build/DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

最终结果：共执行 154 个测试，153 个通过、0 个失败，1 个需要显式环境变量的真实系统注入冒烟
`MacPointerInjectionSmokeTests/testLiveRelativePointerMoveWhenExplicitlyEnabled` 按设计默认跳过。
其中 `LifecycleFailSafeTests` 8 项、新增注入失败释放用例 2 项全部通过；既有假时钟心跳超时及释放后迟到输入测试继续通过。
本轮未运行默认跳过的真实系统辅助功能注入冒烟。

## 6. 未执行的真实设备验收

下列项目需要人工在已授权 Mac 与物理 iPhone 12 上操作；自动工具不能模拟手指拖拽中的真实旋转、锁屏、来电、无线断开或系统级辅助功能权限撤销，因此本轮不勾选为真机通过：

- 拖拽中把 iPhone 12 横屏旋转 180°、锁屏、切到后台、打开设置、触发来电或其他系统 interruption，实际 Mac 不残留左键，返回后只有新落指产生输入。
- 在真实物理 Wi-Fi 中断再恢复、关闭或暂停接收端再恢复，确认 Bonjour 重新发现与自动认证恢复的时延可接受且不重播旧手势。
- 在 Mac 菜单栏观察等待、已连接、认证失败、权限/注入错误、断开的实际显示；在持有拖动时撤销辅助功能授权后退出、观察释放失败保持与恢复后重试成功。
- 实际拖动窗口/跨文本选择中释放一次，确认目标 App 不出现粘滞选择或误松开；这是物理鼠标事件结果，不能由记录注入器代替。
