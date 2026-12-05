# 斐讯 R1 的 Windows 投音与延迟测试

在 Windows 上通过 Stream To Speaker 把系统声音投到斐讯 R1。AirPlay 适合追求较低延迟的场景，DLNA 兼容层用于仍需使用 DLNA 的情况。附带一个离线页面，用手机录像估算从屏幕发出同步信号到音响出声的时间。若只想把 R1 当纯外放使用，还可以用应用层方法关闭「小讯小讯」语音唤醒（可随时回退），并部署一个看门狗：断流约 12 秒内自动恢复，R1 接收端崩溃后也能在约 16 秒内自愈，且在你主动切到耳机时不会抢回声音。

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
| 接收端崩溃自愈 | 模拟 R1 接收端崩溃后 **16 秒**自动恢复，音频未回退到耳机。主动切到耳机时看门狗不抢回声音。 | 看门狗计时 + R1 侧 wlan0 流量计数（125 KB/s）。 |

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

Stream To Speaker 0.2.0 在本设备上实测有三类稳定性问题：

1. **静默退出**——进程无日志、无崩溃事件直接消失，内置守护不可靠；
2. **切换默认输出（如插拔耳机）时崩溃**——退出码 0xC0000005 访问违例、0xC0000374 堆损坏，其内置守护随即记录「giving up」并留下残骸进程；
3. **只在观察到默认输出变化时才发起 AirPlay 握手**——若启动时输出已经是 Stream 虚拟端点，它会一直卡在 `found ...; connecting` 而不发送 RTSP（接收端能看到 TCP 连接建立并分配端口，但收不到 OPTIONS，表现为 52244 上出现大量 TimeWait）。

仓库中的 [r1-audio-watchdog.ps1](r1-audio-watchdog.ps1) 是一个独立看门狗，配合 [set-default-audio.py](set-default-audio.py) 工作。

### 判定逻辑

看门狗每 6 秒一轮，先探测再决策，以区分「设备故障」与「用户主动切换」：

| 观察到的情况 | 动作 |
| --- | --- |
| 存在到 R1 RTSP 端口的已建立 TCP 连接 | 健康，不动作 |
| 无连接，且 R1 端口**不可达** | 判定接收端故障，通过无线 ADB 拉起（60 秒冷却） |
| 无连接，端口可达，用户**不在** R1 | **完全静默**：不唤醒、不重启。仅当程序已死才重启，并在启动后把输出恢复为用户原设备 |
| 无连接，端口可达，用户在 R1，程序已死 | 重启 Stream |
| 无连接，端口可达，用户在 R1，程序存活 | 先切换一次输出把它唤醒（最多 2 次），仍无效再重启 |

**「用户在 R1」的定义**：Console 与 Multimedia 两个角色都指向 Stream 虚拟端点。这两个角色承载播放音频；Communications 常被通话类软件单独控制，不作为判断依据。

要点：

* **R1 地址与 RTSP 端口不写死**，从程序日志的 `session up … (RTSP)` 行解析，接收端重启换端口也能跟上。
* **当前输出直接读 Windows**（`set-default-audio.py --get-all`），不依赖程序日志——程序不记录输出变化时，日志里最后一条记录会过期，早期版本因此会在输出其实在 R1 时误判为「用户切了耳机」而永久让路。
* **绝不抢走你正在用的设备**。Stream To Speaker 启动时必定把 Windows 默认输出指向自己的虚拟端点，所以「重启程序」这个动作本身就可能把耳机抢走。看门狗因此只在确认你就在 R1 时才自愈；你用耳机时它保持静默，程序死了才会重启，并且**重启后立刻把 Console 与 Multimedia 恢复为你的设备**。读不到输出状态时同样静默——宁可不自愈也不猜。
* **唤醒机制**：针对上面第 3 类问题，恢复顺序必须是「先启动程序、再切换输出」，反之无效。唤醒只在用户本来就在 R1 时执行。
* Stream To Speaker 的安装路径自动探测（默认 Program Files 与 D:\ 盘均会尝试）；Stream 虚拟端点 GUID 按名称自动探测。需要按你的设备改的只有 `$playerArgs` 中的扬声器名称。

### 实测结果

* 手动杀掉全部进程后约 **12 秒**恢复会话（典型 12~15 秒，最坏约 20 秒）。
* 模拟 R1 接收端崩溃（`am force-stop com.droidlogic.mediacenter`）后 **16 秒**自动恢复，音频未回退到耳机。
* 切回 R1 虚拟扬声器后 **2 秒**内重建会话。
* **戴着耳机时程序崩溃**：看门狗重启程序后把输出恢复为耳机，三个角色均未被抢走（从判定到恢复完成约 10 秒）。
* **戴着耳机且程序正常**：观察 45 秒，看门狗零动作。

### 部署

用任务计划程序创建「登录时」触发的任务（只限当前用户会话），操作为：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "<r1-audio-watchdog.ps1 的完整路径>"
```

任务设置建议允许失败后每 1 分钟重启（上限 999 次）且无执行时限，这样看门狗自身异常也能被调度器拉起。动作日志在 `%LOCALAPPDATA%\StreamToSpeaker\watchdog.log`。

看门狗依赖 Python 3（调用 `set-default-audio.py`）与 platform-tools（`adb`，用于接收端恢复）。缺少任一项时看门狗仍会运行，只是对应能力被禁用并写入日志。**脚本含中文注释，请保持 UTF-8 BOM 编码**——PowerShell 5.1 会把无 BOM 的 UTF-8 中文按 GBK 读取，某些字符的字节组合会被误解为 `{}` 或引号，导致解析失败。

## 故障排查

以下问题均在本设备实测遇到过，与语音唤醒是否关闭无关：

* **测试音频无声且程序随即消失**：用**单声道或非 44.1 kHz 立体声**的 WAV 触发播放会让 Stream 静默退出（测试音频务必用 44.1 kHz 立体声）。
* **切换输出设备时程序崩溃并弹「stopped because of an error」**：实测切换默认输出（如插拔耳机）可触发 0xC0000005 / 0xC0000374 崩溃，且其内置守护可能就此「giving up」不再拉起。部署上面的看门狗即可自动恢复；崩溃弹窗可点 Close 关闭。
* **没动任何设置，声音却「自动切到耳机」，手动切回过一会又变回耳机**：这不是切换问题，而是 R1 接收端崩溃的连锁反应。`com.droidlogic.mediacenter` 在 ART 垃圾回收中发生 native crash（`SIGSEGV in MarkSweep::MarkRootsCheckpoint`，属 Android 5.1 的 GC 缺陷，与隐藏语音包无关）后，Android 对连续崩溃 2 次的 Service 记录 `crashed 2 times, stopping` 并**不再重启它**，RAOP 端口随之永久消失，Stream 的重连全部被拒（`os error 10061`），音频只能回退到物理耳机。手动切回 R1 会立刻再次失败，所以表现为「反复跳回耳机」。看门狗 v3 会探测端口可达性并通过 ADB 拉起接收端（实测 16 秒恢复）。
* **戴着耳机时声音突然跑到 R1 音响**：若看门狗日志里出现 `restarting stream-to-speaker`，那是它造成的。Stream To Speaker 启动时必定把 Windows 默认输出指向自己的虚拟端点，因此「重启程序」本身就可能抢走耳机；早期版本的看门狗在「程序不在运行」时无条件重启，没有检查你正在用什么设备，也没有在重启后恢复输出。v4 已修复：用户不在 R1 时看门狗完全静默，程序死了才重启并立刻把 Console 与 Multimedia 恢复为你的设备。
* **接收端崩溃后不会自愈，只能从外部拉起**：`.airplay.AirPlayService` 未导出，shell 直接 `am startservice` 会报 `Requires permission not exported from uid 10009`。可行的方式是 `am start -n com.droidlogic.mediacenter/.MediaCenterActivity`，它会重新绑定 AirPlay/DLNA/daemon 全部服务。看门狗用的就是这条命令。
* **程序启动后一直卡在 `found ...; connecting`，R1 完全没有声音**：这是 Stream To Speaker 0.2.0 的行为——它只在观察到 Windows 默认输出**发生变化**时才发起 AirPlay 握手。若启动时输出已经是 Stream 虚拟端点，它不会发送 RTSP。解决办法是把输出切到别的设备再切回（`set-default-audio.py --wake`），看门狗在检测到「输出在 R1 却无会话」时会自动执行这一步。
* **用 COM 设置默认音频设备时报 `E_NOINTERFACE (0x80004002)`**：网上广泛流传的 IPolicyConfig IID `{f8679f50-850a-41cf-bc95-28508e9f9f31}` 是错的，在 Windows 10 22H2 (build 19045) 上必然失败。正确值是 `{f8679f50-850a-41cf-9c72-430f290290c8}`；CLSID `{870af99c-171d-4f9e-af0d-e63df40c2bc9}` 无误（用 IUnknown 查询可验证 CLSID 是否有效）。另外必须先 `CoInitialize`，否则报 `CO_E_NOTINITIALIZED (0x800401F0)`。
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

