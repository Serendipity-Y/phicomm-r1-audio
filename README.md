# 斐讯 R1 的 Windows 投音与延迟测试

在 Windows 上通过 Stream To Speaker 把系统声音投到斐讯 R1。AirPlay 适合追求较低延迟的场景，DLNA 兼容层用于仍需使用 DLNA 的情况。附带一个离线页面，用手机录像估算从屏幕发出同步信号到音响出声的时间。若只想把 R1 当纯外放使用，还可以用应用层方法关闭「小讯小讯」语音唤醒（可随时回退），并部署一个看门狗让断流在约 12 秒内自动恢复。

## 实测效果

以下结果来自一台斐讯 R1、Windows 和 Stream To Speaker 0.2.0 的组合。

| 方案 | 观察结果 | 测量口径 |
| --- | --- | --- |
| AirPlay 低延迟 | **300 毫秒**缓冲，R1 握手报告下限 **250 毫秒**。R1 实际发出了测试音。试听音乐并对照歌词时，未察觉明显的出声延迟或歌词错位。 | 300 毫秒来自有效会话的 AirPlay 同步日志。歌词对照是单一环境下的主观试听，端到端出声延迟尚无声学测量结果。 |
| 原版 DLNA | 两次事件订阅各超时约 10 秒，实时 WAV 播放仍可能无声。 | Stream 日志和 R1 的实际 HTTP 响应。 |
| 兼容层 DLNA | R1 实际出声。一次对照测试中，两项订阅均在 1 秒内完成。连续播放时观察到约 **20 秒**落后。 | 20 秒取自取流经过时间与 R1 播放位置的差值。取样时设备处于连续播放状态。 |
| 手机闪屏测量 | 测试页发出四组闪光和提示音，可用于估算实际延迟。 | 同一段原视频中，逐组比较首个白屏帧与声音起点。 |
| 语音唤醒关闭 | 隐藏语音包后喊「小讯小讯」无响应；原厂 AirPlay 新建会话正常，音乐实际出声。 | 唤醒无响应为人工实测；会话重建与出声经程序日志和 R1 侧流量计数验证。 |
| 断流自动恢复 | 手动杀掉程序全部进程后约 **12 秒**重建 AirPlay 会话并继续出声。 | 看门狗恢复计时，实测恢复后实例稳定存活。 |

300 毫秒和 20 秒分别来自协议设定和播放器进度，不能用来计算端到端延迟的降幅。接收端实现、固件和网络条件会影响结果。

## 推荐设置：AirPlay

1. 从 [Stream To Speaker 官方发布页](https://github.com/Mihonarium/StreamToSpeaker/releases) 安装 Windows 版本。R1 和电脑连接到同一个局域网，R1 的 AirPlay 接收服务要开启。
2. 在 Stream 中选中 R1 的 AirPlay 条目。示例名称是 `Airplay-r1`。在该扬声器的传输方式中选 **Less delay**，起始值设为 **300 ms**。设定过低造成断音时，可以适当调高后重新连接。 [Stream 的延迟说明](https://github.com/Mihonarium/StreamToSpeaker/blob/v0.2.0/TECHNICAL.md#delay)
3. 将电脑的输出切到 Stream To Speaker，播放一段内容确认音源来自 R1。

### 登录时自动连接

可以用 Windows 任务计划程序为当前用户添加一个**登录时**触发器，延迟 30 秒，让 WLAN 先连接。任务设为只在用户登录时运行。操作选择 Stream 的可执行文件，参数如下。将扬声器名称换成这台电脑上实际显示的名称。

```text
--startup --player "Airplay-r1" --no-discovery --no-sendspin
```

创建后手动运行一次任务，确认能连上 R1。若之前已启用 Stream 自身的登录启动，关闭旧启动项以免实例冲突。自动连接期间，电脑的声音会切到 R1。 [Windows 登录触发器文档](https://learn.microsoft.com/en-us/windows/win32/taskschd/logontrigger-delay)

## 关闭语音唤醒（保留 AirPlay 投音）

R1 的常驻唤醒「小讯小讯」在 Windows 投音场景下是误触发来源。以下方法通过 ADB 隐藏语音包，属于应用层改动：不改分区、不卸载系统包、可随时回退。适用于固件 3448、已开启无线 ADB（默认端口 5555）的 R1。

复用前提：Windows 上安装 [platform-tools](https://developer.android.com/tools/releases/platform-tools) 并让 `adb` 在 PATH 中；音箱的无线 ADB 需已处于开启状态（如何开启不在本文范围）。执行前先 `adb connect <R1 地址>:5555`。

### 先厘清接收端的真实归属

实测确认 R1 的原厂 AirPlay/DLNA 接收端是 **`com.droidlogic.mediacenter`**（Rockchip MediaCenter，内置 HPPlay/HappyCast SDK，RAOP 端口 52244、DLNA 描述端口 38520 均由它持有），而不是 `com.phicomm.speaker.*` 系列包。语音包 `com.phicomm.speaker.device`（Unisound）是独立的系统应用。

因此**隐藏语音包不影响 AirPlay 新建会话**。曾经观察到的「隐藏后 RTSP SETUP 被接收端关闭」另有原因：R1 的接收端在旧会话结束后约有 **20 秒冷却期**，期间新的 SETUP 会被拒绝。排查重连问题时，先断开旧会话并稍等片刻再测，避免把冷却期误判为语音包依赖。

### 操作

仓库中的 [r1-voice-control.ps1](r1-voice-control.ps1) 封装了验证、隐藏和恢复三个动作，内置了对固件版本与包布局的检查：

```powershell
.\r1-voice-control.ps1 -Action Verify   -Target <R1 的 ADB 地址>
.\r1-voice-control.ps1 -Action Hide     -Target <R1 的 ADB 地址>
.\r1-voice-control.ps1 -Action Restore  -Target <R1 的 ADB 地址>
```

核心命令等价于（该固件的 `pm` 包装器损坏，需用 pm.jar 变通执行）：

```powershell
adb -s <地址> shell "CLASSPATH=/system/framework/pm.jar app_process /system/bin com.android.commands.pm.Pm hide --user 0 com.phicomm.speaker.device"
```

隐藏后：

* 唤醒失效——实测喊「小讯小讯」无响应，语音进程已退出，日志不再出现唤醒事件。
* AirPlay 播放、新建会话、断开重连均正常（已实测出声并核对流量）。
* 隐藏状态写入包管理器设置，**跨音箱重启保留**。

注意事项：音箱整机断电重启后，无线 ADB 是否自动恢复未在本设备上验证过，重启前先确认这一点。恢复语音功能时运行 `Restore` 并确认语音进程重新启动。

## 备选：DLNA 兼容层

适用于设备能被发现，普通音频文件能播，而 Stream 的实时音频无声或连接卡住的情况。需要 Windows、Python 3.10 或以上版本及已安装的 Stream To Speaker 0.2.0。先从托盘退出原版 Stream。然后在项目目录打开 PowerShell，运行下面的命令。

```powershell
py -3 .\dlna-bridge.pyw --speaker 192.0.2.20
```

用 R1 的实际局域网 IPv4 地址替换 `192.0.2.20`。如果设备描述的端口不是 `38520`，加 `--speaker-port <端口>`。如果 Stream 安装在自定义位置，加 `--stream-exe "<可执行文件完整路径>"`。脚本会打开 Stream 并选中兼容条目。关掉 Stream 窗口可结束投音。

兼容层读取到 R1 的订阅状态和 SID 后立刻回给 Stream，使 Stream 能确认 R1 的初始事件通知。它还把 WAV 和 HTTP 的长度字段改为一致的有限长度，使测试设备能持续播放。每次连接最长约 1 小时。兼容层在本机运行，仅将指定 R1 的请求转给本次 Stream 实例。

## 稳定性：断流看门狗自动恢复

Stream To Speaker 0.2.0 在本设备上实测有两类稳定性问题：一是**静默退出**（进程无日志、无崩溃事件直接消失，内置守护不可靠）；二是**切换默认输出（如插拔耳机）时崩溃**（退出码 0xC0000005 访问违例、0xC0000374 堆损坏），其内置守护随即记录「giving up」并留下残骸进程。仓库中的 [r1-audio-watchdog.ps1](r1-audio-watchdog.ps1) 是一个独立看门狗：

* 每 6 秒检查「是否存在到 R1 RTSP 端口的已建立 TCP 连接」（即 AirPlay 会话健康；端口从程序日志自动解析）；失败 1 次即清掉全部实例（含残骸）并重启 Stream，约 6 秒内重建会话；45 秒内新启动的实例享有宽限期不会被误杀。
* 实测手动杀掉全部进程后约 **12 秒**恢复会话（典型 12~15 秒，最坏约 20 秒），恢复后实例稳定存活。
* **智能让路**：主程序存活且默认输出被切到耳机/本机时自动停手，耳机正常出声；切回 R1 的虚拟扬声器后同样在约 12~15 秒内自动恢复，无需手动重启任何东西。
* **防死角设计**：程序崩溃后其日志里最后一条输出记录会过期——看门狗只在主程序存活时才据此让路；程序已死（或只剩守护残骸）时一律拉起，避免「崩溃 + 过期的耳机记录」组合造成永久无声（该死角实测复现并验证已修复）。
* Stream To Speaker 的安装路径会自动探测（默认 Program Files 与 D:\ 盘均会尝试）；RTSP 端口从程序日志自动解析（接收端重启换端口也能跟上）；虚拟扬声器端点 GUID 在会话健康时自动学习。需要按你的设备改的只有 $playerArgs 中的扬声器名称。

部署：用任务计划程序创建「登录时」触发的任务（只限当前用户会话），操作为：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "<r1-audio-watchdog.ps1 的完整路径>"
```

任务设置建议允许失败后每 1 分钟重启（上限 999 次）且无执行时限，这样看门狗自身异常也能被调度器拉起。动作日志在 `%LOCALAPPDATA%\StreamToSpeaker\watchdog.log`。极端情况下（恰逢程序已死的空档插耳机）看门狗可能把流拉回一次，在音量菜单再点一次耳机即可。

## 故障排查

以下问题均在本设备实测遇到过，与语音唤醒是否关闭无关：

* **测试音频无声且程序随即消失**：用**单声道或非 44.1 kHz 立体声**的 WAV 触发播放会让 Stream 静默退出（测试音频务必用 44.1 kHz 立体声）。
* **切换输出设备时程序崩溃并弹「stopped because of an error」**：实测切换默认输出（如插拔耳机）可触发 0xC0000005 / 0xC0000374 崩溃，且其内置守护可能就此「giving up」不再拉起。部署上面的看门狗即可自动恢复；崩溃弹窗可点 Close 关闭。
* **Windows 明明在渲染、R1 却无声且流量只有静音水平**：采集侧卡死。重启 Windows 音频服务再重启 Stream 实例可恢复：

  ```powershell
  Restart-Service Audiosrv -Force
  ```

* **第三方接收器实测结论**：AirPin LITE（com.waxrain.airplayer v5.7.1，minSdk 14，厂商签名）在 R1 上 mDNS 通告与 RTSP 握手正常，但内部播放器报 `Error (-10000,0)`，AirPlay 与 DLNA 两条路径都无法实际出声，且关键设置被付费墙锁定，判定该固件上不可用。继续用原厂接收端即可。
* 程序的历史崩溃率较高（旧实例累计自动重启数百次），配合上面的看门狗可把中断控制在十几秒内。

## 用手机实测出声延迟

1. 双击 [latency-test.html](latency-test.html)，在电脑的 Edge 或 Chrome 打开。
2. 手机靠近 R1，用普通视频模式以 60 帧/秒拍到电脑屏幕和 R1 的声音。把闪光区完整置于画面内。
3. 点「开始测试」，录完四次闪光和提示音。用能查看视频帧和音轨波形的编辑器打开原片，逐组取音频起点时间减去首个白屏帧时间，再取中位数。
4. 记录每组差值和录像帧率。60 帧/秒时一帧约 16.7 毫秒，摄像头同步、屏幕刷新和麦克风到 R1 的距离也会带来误差。

## 许可

本仓库中的脚本、测试页面和文档采用 [MIT 许可证](LICENSE)。Stream To Speaker 由上游单独分发并适用其许可证。 [上游已发布二进制许可](https://github.com/Mihonarium/StreamToSpeaker/blob/v0.2.0/LICENSE-BINARIES.md)

