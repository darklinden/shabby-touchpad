# 07 抖动输入证据：受控积压、累计恢复与安全释放

记录日期：2026-12-26（本机 PST）。本记录只描述可复现的自动化结果及其边界，不把确定性传输测试当作物理无线网络或真机手感验收。

## 1. 验证对象与证据等级

- 加密与认证没有被替身替换。以下每个会话都由真实 OpenSSL 4.1.1 TLS 1.3 外部 PSK 产生与消费密文，使用 `TLS_AES_256_GCM_SHA384` 和真实有限域帧、序号、心跳与状态机。
- `ManualSessionTransport` 只替代 `NWConnection` 的传输回调：它接收真实掌上端 `SessionChannel` 已经加密好的密文并暂存，可扣住 `send` 完成回调、按 FIFO 恢复，再把密文原文交给另一端的真实 `SecureSession` 或 `ReceiverServer` 通道。它不生成、改写、简化或跳过任何 TLS 记录。
- 真实本机 TCP 路径继续由 `ClientConnectorTests`、`ReceiverInjectionTests` 覆盖；本轮完整套件同时通过这两组真实套接字集成回归。
- 未执行真实物理无线局域网上的可控排队、物理 iPhone 触控积压或人工手感测量；本节恢复表现是事件级、最终累计值与顺序验证，不是毫秒延迟、吞吐或零误判承诺。

## 2. 实际队列与表示界限

| 项目 | 实际实现界限 | 超限行为 |
| --- | --- | --- |
| 传输流水线 | `SessionChannel.defaultMaximumInFlightSends = 8` 个尚未回调完成的 `send` | 达到窗口后停止提交新密文；新输入只进入待发合并队列 |
| 待发有序段 | `SecureSession.maximumPendingInputRuns = 128` 段 | 追加新段前失败关闭，清空整个待发队列，不部分重放 |
| 待发拆分预算 | 按合并结果估算的合法帧总数最多 `256` 帧 | 同类反复累计同样受限；超预算失败关闭，不部分重放 |
| 指针或滚动单帧每轴绝对值 | `1_000_000` | 合并累计值超出时拆分为多个合法帧，累计总量不截断 |
| 线协议单帧总长度 | 最多 256 字节 | 原有长度、版本、类型、有限浮点与严格序号校验不变 |
| 合并范围 | 仅相邻同类指针移动或仅相邻滚动 | 左右键、点击次数、双击边界、拖拽起止永不合并；不同 kind 不交叉合并 |
| 保活初值 | 心跳间隔 1 秒、存活超时 5 秒，`SessionTiming` 可调 | 必须有限、`heartbeatInterval >= 0.05` 且 `livenessTimeout >= 2 * heartbeatInterval` |
| 终止密文排空 | 最多 `1` 秒注入时钟 | 到期或发送失败强制收尾并取消传输；无终止密文立即收尾 |

已经进入传输流水线窗口的前缀密文代表已经提交给传输的输入，最多 8 次发送；恢复后它们可能仍单独到达，内核或网络也可能进一步拆分/合并 TCP 段。合并只作用于尚未提交的待发输入，绝不会重新加密或重复提交在途前缀。若窗口为 1，最多只有首条已在途移动单独到达，其余从第二条起按累计结果恢复；生产默认窗口为 8，确定性测试同时覆盖两种窗口，避免把内部可调状态误写成生产行为。

## 3. 受控延迟下的恢复

执行：

```bash
xcodebuild -project ShabbyTouchpad.xcodeproj -scheme ShabbyProtocol \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData -quiet build-for-testing
xcrun xctest -XCTest ShabbyProtocolTests.PointerProtocolTests \
  DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

本轮结果：`PointerProtocolTests` 28 项全部通过。其中与抖动直接相关：

- `testSessionChannelHoldsBackEncryptionUntilInFlightSendCompletesThenDeliversCoalescedOrder`：
  将窗口设为 1 并在真实 TLS 握手后扣住首个 `send` 的完成回调。首条移动 `(2, 0)` 的密文已单独提交并在传输中；
  期间送入三条相邻移动 `(3, 1)`、`(-1, 2)`、`(4, -1)`、两条带符号相反轴滚动 `(1.5, -2)` 与 `(2.5, 1)`、
  一次左键单击及点击后的移动 `(5, 0)`。扣住期间传输队列没有新增密文，接收端也没有提前收到第二条记录；
  恢复后实际注入事件依次为 `.pointerMoved(2, 0)`、`.pointerMoved(6, 2)`、`.scroll(4, -1)`、`.leftClick(.single)`、`.pointerMoved(5, 0)`。
  最终位置 `(13, 2)` 等于全部已接受移动之和；首条在途移动没有再次进入累计，滚动总量没有因方向相反而被丢弃，点击后的移动没有并入点击前的累计段。
- `testDefaultInFlightWindowCoalescesOverflowWhilePreservingCumulativePositionScrollAndClickOrder`：
  不覆写默认值，使用实际生产窗口 8。先送入 `(1,0)` 到 `(8,0)` 共八条移动，观察到八条真实密文均已提交且八个完成回调被扣住。
  此后送入的 `(2,1)`、`(-1,2)`、`(4,-1)` 合并成 `(5,2)`；两次滚动合并成 `(4,-1)`；随后是双击边界；点击后的移动合计 `(4,1)`。
  恢复后尾部事件严格为移动 `(5,2)`、滚动 `(4,-1)`、左键双击、移动 `(4,1)`；最终位置 `(45, 3)`，
  等于前八条增量之和 `(36, 0)` 加尾部两段移动 `(5, 2)` 与 `(4, 1)`。没有中间溢出移动被单独发送，也没有按钮越过相邻累计段。
- `testBackloggedPointerMovesCoalesceWithoutReplayingOrDoubleCountingInFlightMotion`、`testBackloggedScrollsCoalesceWhilePreservingEverySignedDelta`、
  `testBackloggedBoundariesAndDragRemainOrderedAroundCoalescedMotion`：在协议累计层分别核对已发出前缀与待发累计不双计、
  带符号二维滚动总量不丢失、拖拽起止与点击边界按输入顺序围绕合并段生效。
- `testOversizedCoalescedMotionAndScrollSplitWithoutLosingDisplacement`：合并后单轴超过 `1_000_000` 自动拆帧，各帧合法且和等于累计值。
- `testAlternatingPendingRunsAreBoundedAndOverflowFailsClosedWithoutPartialReplay`：交替边界最多容纳 128 段，第 129 段触发失败关闭，队列清空，任何待发输入都不被重放。
- `testSameKindAccumulationIsBoundedByProjectedFramesAndOverflowFailsClosedWithoutPartialReplay`：连续 256 次累计 `dx = 1_000_000` 仍在估算 256 帧预算内且保持连接，未发出任何部分密文；第 257 次同类累计超过预算，立即以 `.internalFailure` 关闭并清空全部待发量，零部分重放。
- `testDirectBoundaryFlushesEarlierQueuedMotionBeforeTakingEffect`：旧直接发送入口先排空更早的待发移动，再发送边界。
- `testInboundHeartbeatKeepsBackpressuredChannelAliveAndQueuesPongUntilSendWindowRecovers`：窗口设为 1，首条真实移动密文已按序交给服务端但客户端发送完成回调仍被扣住。
  在发送被阻塞时交付真实服务端 `ping(0)`，客户端仍能接收并刷新心跳活性，将 `pong(0)` 排在待发密文中而不是丢失或提前并发发送。
  假时钟推进到距握手 6.5 秒但距该入站心跳仅 2.5 秒时，客户端仍保持存活；恢复发送完成回调后，服务端按序收到并确认 `pong(0)` 与客户端 `ping(1)`。
  之后不再交付入站心跳，假时钟推进到距上次合法入站心跳 6.1 秒时客户端独立以 `.heartbeatTimeout` 失败。这验证通道接收不受发送背压饿死，而心跳活性仍只由合法心跳而非业务移动刷新。
- `testTerminalAlertDrainSurvivesConnectionTimeoutAndCompletesWithoutTransportFailure`：在假时钟 0 建连并确认存活，发送一条移动并扣住其完成回调，再把真实服务端密文篡改后在假时钟 6 秒（已超过 5 秒连接建立超时）交付。
  客户端立即产生 `.failed(.integrityFailure)` 事件并暂存真实 TLS 告警密文；等待 0.6 秒真实定时器周期后既未误触发传输失败，也未提前取消，仍等待终止发送。
  放行首个发送完成后告警作为下一条真实密文提交；再放行终止发送完成，通道只触发一次 `onFinished`，`onTransportFailure` 保持 0。
- `testStalledTerminalAlertDrainHasBoundedDeadlineAndReleasesTransport`：同样的终止告警等待场景中不放行发送回调，把注入时钟从 6.0 推进到 7.1 秒（超过 1 秒排空预算）；
  通道主动结束并取消传输，释放未完成发送，只触发一次 `onFinished` 而不误报传输故障。这说明终止排空不会因失联完成回调永久滞留。

这里的“无旧轨迹重放”精确指尚未提交的积压增量不会逐条重演；已提交但完成回调被延迟的少量前缀是真实在途输入，只应用一次。测试证明的是事件顺序与最终总位移/总滚动量，不宣称物理显示屏上的光标采样轨迹在每一瞬间都没有中间点。

## 4. 重排、重复与心跳解耦

执行：

```bash
xcrun xctest -XCTest ShabbyProtocolTests.SecuritySessionTests \
  DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

本轮结果：`SecuritySessionTests` 12 项全部通过。新增或直接相关的确定性结果：

- `testJitteredHeartbeatScheduleKeepsLiveSessionsConnectedBelowLivenessTimeout`：真实 TLS 会话设心跳 1 秒、存活 3 秒，用注入时钟在 1.8、3.9、6.0、8.1 秒才推进（间隔 1.8、2.1、2.1、2.1 秒，均偏离 1 秒调度且小于 3 秒存活上限）。每次推进双方仍完成合法心跳交换并保持连接；11.2 秒距上次合法入站心跳 3.1 秒时客户端以 `.heartbeatTimeout` 失败且不再发心跳。
- `testBusinessMotionDoesNotReplaceHeartbeatLivenessOrDelayTimeoutUntilNextMove`：服务端在 0 完成连接，在 1.99 秒收到合法指针移动并产生移动事件，但业务移动不刷新 `lastValidInboundAt`；2.01 秒独立 `tick` 立即以 `.heartbeatTimeout` 失败，不等待下一条移动。
- `testReorderedOrReplayedScrollAndPointerRecordsNeverReachInputEventsAgain`：把较新的真实滚动密文先交给期待较旧移动记录的接收端，以 `.integrityFailure` 拒绝且不产生滚动事件；滞留的较旧密文随后也不能再产生移动。重复提交同一真实滚动密文首条恰产生一次滚动，重放以 `.integrityFailure` 拒绝且没有第二次滚动。
- `testInboundMotionOrHeartbeatArrivingAfterLivenessDeadlineCannotInjectOrReviveBeforeNextTick`：存活上限 3 秒、初始合法心跳在 0 秒。定时器尚未执行时把真实移动密文在 3.1 秒交给接收端，`receive` 直接以 `.heartbeatTimeout` 失败且事件只有该失败状态，没有移动；后续 `tick` 不再产生事件。
  另一会话在 2.0 秒由客户端产生合法 `ping(1)` 密文但延迟到 3.1 秒才交付，服务端同样直接心跳超时，不把该迟到心跳作为续期事件。
- `testSessionTimingRejectsSubMinimumHeartbeatOrInsufficientRoundTripWindow`：拒绝 0.04 秒心跳、存活窗口不足两个心跳周期、零/NaN/无限值，接受边界 `heartbeatInterval = 0.05`、`livenessTimeout = 0.1`；避免公开调参出现定时器粒度本身无法满足的必断配置。
- 既有 `testTamperedAuthenticatedRecordIsRejectedWithoutHeartbeatEffect`、`testReplayedAuthenticatedRecordIsRejectedWithoutRepeatingHeartbeatEffect` 与指针/点击篡改重放测试继续通过，覆盖认证记录重复不会重复注入。

## 5. 活动拖拽超时释放与迟到丢弃

执行：

```bash
xcrun xctest -XCTest ShabbyProtocolTests.ReceiverInjectionTests \
  DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

本轮结果：`ReceiverInjectionTests` 17 项全部通过（含原有真实 TCP 拖拽、释放重试、撤销与自然方向回归）。与安全释放直接相关：

- `testActiveDragHeartbeatTimeoutReleasesLeftButtonOnceAndDropsLateMotion`：启动真实接收端并挂接真实 TLS 1.3 服务端通道，假时钟初值 0，心跳 1 秒、存活 3 秒。
  客户端经通道发送拖拽开始与两条移动，注入端口实际得到 `leftButtonDown(.single)`、移动 `(4,-3)`、移动 `(-2,5)`。
  客户端再发送移动 `(3,1)` 并扣住其真实密文；时钟推进到 2.2 秒并等待超过两个真实定时器周期，确认尚未超时仍连接、注入端口没有抬起。
  随后把已扣住的 `(3,1)` 在期限内按序放行并以真实通道双向往返 `ping`/`pong`，注入端口得到该移动且拖拽仍保持左键。
  时钟推进到 4.2 秒（已超过自建连起算的 3 秒期限，但距最近一次合法心跳仅两个心跳周期）再次等待 0.6 秒真实定时器并双向交换心跳，
  状态仍为 `.connected`，注入端口没有抬起。
  之后新生成一条 `(9,-9)` 的真实加密移动密文并扣在传输中，不再往返心跳。时钟推进到 7.5 秒后接收端由独立通道定时器发现心跳超时，
  注入端口得到且仅得到一次 `leftButtonUp(.single)`，位于全部拖动移动之后；状态转为 `.waiting` 且 `connectedClient == nil`。
  此时再把扣住的迟到移动密文交给旧传输，通道已经取消、接收端保持等待，注入端口命令与尝试记录都没有新增任何移动或第二次抬起。
- `testFailedTimeoutDragReleaseIsRetainedAndRetriedUntilSuccessfulOnce`：同样的活动拖拽与真实心跳超时路径，注入器对首次抬起返回 `.systemRejected`。
  接收端没有丢弃失败或假定已释放，而是保留待释放状态并报告不可用；注入恢复后授权轮询自动重试抬起成功一次。
  最终成功命令是按下、移动、一次抬起；尝试记录是按下、移动、一次失败抬起、一次成功抬起，之后保持稳定不再重复抬起。
- 既有正常仍存活拖拽回归继续通过：未超时、权限仍可用且无失败时不会因普通轮询释放左键；瞬态释放失败、权限撤销与恢复、结束帧早于物理释放确认到达等路径保持原语义。

## 6. 完整回归

```bash
xcrun xctest DerivedData/Build/Products/Debug/ShabbyProtocolTests.xctest
```

最终结果：共执行 144 个测试，143 个通过、0 个失败，1 个真实系统注入冒烟 `MacPointerInjectionSmokeTests/testLiveRelativePointerMoveWhenExplicitlyEnabled` 按设计默认跳过。
完整套件包含真实本机 TCP/Bonjour 路径的连接器认证/拒绝、不同窗口下的真实 TLS 1.3 受控积压、接收端注入端口顺序与释放重试。
`ShabbyTouchpadMac` 与 `ShabbyTouchpadIOS`（arm64 iOS Simulator）在 `CODE_SIGNING_ALLOWED=NO` 下分别构建成功；该构建只验证编译链接，不代表新的真机安装。
本轮未运行默认跳过的真实系统辅助功能注入冒烟，也未进行物理无线局域网排队与真机三指拖拽人工验收。
