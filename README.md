# 斐讯 R1 的 Windows 投音与延迟测试

在 Windows 上通过 Stream To Speaker 把系统声音投到斐讯 R1。AirPlay 适合追求较低延迟的场景，DLNA 兼容层用于仍需使用 DLNA 的情况。附带一个离线页面，用手机录像估算从屏幕发出同步信号到音响出声的时间。若只想把 R1 当纯外放使用，还可以用应用层方法关闭「小讯小讯」语音唤醒（跨重启保留、可随时回退）、开启底灯多色呼吸灯效，并部署一个看门狗：断流约 12 秒内自动恢复，R1 接收端崩溃后 2~3 秒内自愈，程序回退耳机后可自动拉回 R1，且在你主动切到耳机时绝不抢回声音。

## 实测效果

以下结果来自一台斐讯 R1（固件 3448）、Windows 10 和 Stream To Speaker 0.2.0 的组合。

| 方案 | 观察结果 | 测量口径 |
| --- | --- | --- |
| AirPlay 低延迟（推荐） | **300 毫秒**缓冲为最优解（R1 握手报告硬下限 **250 毫秒**）。真 4K 60 fps 实测端到端声学延迟约 **516 毫秒**（`300 / 275 / 250 ms` 分别为 `515.8 / 530.9 / 532.8 ms`）；试听音乐对照歌词无明显错位。 | 手机 60 fps 原视频（未压缩）逐组取扫频匹配滤波起点减首个白屏帧中位数；试探 150 ms 会被 R1 的 `RECORD 11025` 夹回 250 ms。 |
| 原版 DLNA | 两次事件订阅各超时约 10 秒，实时 WAV 播放仍可能无声。 | Stream 日志和 R1 的实际 HTTP 响应。 |
| 兼容层 DLNA | R1 实际出声。一次对照测试中，两项订阅均在 1 秒内完成。连续播放时观察到约 **20 秒**落后。 | 20 秒取自取流经过时间与 R1 播放位置的差值。取样时设备处于连续播放状态。 |
| 手机闪屏测量 | 测试页发出四组闪光和 850→1450 Hz 扫频提示音，用于估算端到端延迟。 | 同一段 60 fps 未压缩原视频中，按原始音视频时间戳逐组比较声音起点与首个白屏帧。 |
| 语音唤醒关闭 | 隐藏语音包后喊「小讯小讯」无响应；原厂 AirPlay 新建会话正常；**整机 `adb reboot` 重启后隐藏状态保持、无线 ADB 自动恢复、AirPlay 自动重建**。 | 唤醒无响应为人工实测；会话重建与出声经程序日志和 R1 侧流量计数验证。 |
| 断流自动恢复 | 手动杀掉程序全部进程后约 **12 秒**重建 AirPlay 会话并继续出声。 | 看门狗恢复计时，实测恢复后实例稳定存活。 |
| 接收端崩溃自愈 | 模拟 R1 接收端崩溃后 **2~3 秒**自动恢复；连续故障致程序回退耳机时，恢复后约 **17 秒**自动切回 R1；主动切耳机时看门狗完全静默。 | 看门狗 v6 实测计时 + R1 侧 wlan0 流量验证。 |
| 底灯多色呼吸 | 调用原厂 `/system/bin/lights_test` 轮播灯效 `515 / 510 / 511 / 514`，约 **3.35 秒**切换一色并渐亮渐暗；支持 **10 分钟无播放自动熄灯、任意设备复播自动重亮**，且由看门狗 v7 在 R1 重启后自动复活。 | R1 端监测 `wlan0` 实时下行流量（播放 ~70–125 KB/s，静音保活 ~2–4 KB/s）；不改分区、不依赖电脑即可独立计时休眠。 |

300 毫秒为 AirPlay 协议锚点，516 毫秒为包含 Windows 采集、网络、R1 机内 AudioFlinger/DAC 与录制设备固定偏差在内的端到端实测值；接收端实现、固件和网络条件会影响具体数值。

## 推荐设置：AirPlay

1. 从 [Stream To Speaker 官方发布页](https://github.com/Mihonarium/StreamToSpeaker/releases) 安装 Windows 版本（本方案基于 `0.2.0` 验证）。R1 和电脑连接到同一个局域网，R1 的 AirPlay 接收服务保持开启。
2. 在 Stream 中选中 R1 的 AirPlay 条目（示例名称 `Airplay-r1`）。在该扬声器的传输方式中选 **Less delay**，保持默认 **300 ms**（即 `delay_choice = "short"`，不设负偏移）。实测把缓冲继续压到 275 / 250 ms 不会降低端到端延迟，反而削减抗 Wi-Fi 抖动余量；设定低于 250 ms 时会被 R1 协议下限强制弹回。 [Stream 的延迟说明](https://github.com/Mihonarium/StreamToSpeaker/blob/v0.2.0/TECHNICAL.md#delay)
3. 将电脑的输出切到 Stream To Speaker，播放一段音频确认音源来自 R1。
4. （可选调音）默认保持原声直出即可。如需微调听感，点击托盘图标 → `Airplay-r1` 右侧齿轮 → **Tone controls** / **More tone controls...**，软件已内置发送端 10 段均衡器、常用预设（如 `Small speaker`、`Bass cut`、`Voice`）和 `Automatic headroom` 防爆音余量，对 R1 直接生效，无需额外安装 Equalizer APO。

### 登录时自动连接

用 Windows 任务计划程序为当前用户添加一个**登录时**触发器，延迟 30 秒让 WLAN 先就绪，启动参数如下（把 `Airplay-r1` 换成你电脑上实际显示的扬声器名称）：

```text
--startup --player "Airplay-r1" --no-discovery --no-sendspin
```

也可以在 PowerShell 中一键注册与本机完全一致的登录任务（将 `$streamExe` 改为你的实际安装路径）：

```powershell
$streamExe = 'D:\Stream To Speaker\stream-to-speaker.exe'
$action    = New-ScheduledTaskAction -Execute $streamExe `
    -Argument '--startup --player "Airplay-r1" --no-discovery --no-sendspin' `
    -WorkingDirectory (Split-Path $streamExe)
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$trigger.Delay = 'PT30S'
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'Phicomm R1 Audio' -Action $action -Trigger $trigger -Settings $settings -Force
```

创建后手动运行一次 `Start-ScheduledTask 'Phicomm R1 Audio'` 确认能连上 R1。若之前已启用 Stream 自身的登录启动，关闭旧启动项以免实例冲突。自动连接期间，电脑的声音会切到 R1。 [Windows 登录触发器文档](https://learn.microsoft.com/en-us/windows/win32/taskschd/logontrigger-delay)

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

注意事项：已在固件 3448 设备上实测 `adb reboot` 整机重启验证通过——该固件 `/system/build.prop` 持久化了 `service.adb.tcp.port=5555` 与 `ro.adb.secure=0`（无屏免 RSA 授权弹窗），重启后无线 ADB 自动恢复、语音包保持 `hidden=true`、接收端自启并自动重建 AirPlay 会话。不同批次或改版固件重启前仍建议先核查 `build.prop`。恢复语音功能时运行 `Restore` 并确认语音进程重新启动。

## 底灯多色呼吸灯控制（支持 10 分钟闲置自动熄灯与重启复活）

若希望在关闭原厂语音包后仍保留底部 RGB 呼吸灯，并在长期不用时自动关灯，可使用仓库中的 [r1-light-control.ps1](r1-light-control.ps1) 与 [r1-color-breathe.sh](r1-color-breathe.sh)（两文件需放在同一目录）。脚本通过无线 ADB 调用原厂 `/system/bin/lights_test`（不写分区、不改系统文件），在设备端 `/data/local/tmp/r1-color-breathe.sh` 以单实例锁后台循环播放原厂渐亮渐暗灯效 `515`、`510`、`511`、`514`（约 3.35 秒换一色）。

### 智能闲置策略（默认开启）

* **跨设备通用判定**：不能依赖 AirPlay 连接状态或 ALSA 声卡状态（Windows 暂停时 Stream To Speaker 仍会发送静音保活包）。脚本直接在 R1 本地按单调时钟与 64 位无溢出算术监测 `/proc/net/dev` 的 `wlan0` 实时下行流量（真实播放约 `30–125 KB/s`，静音保活仅 `~2–4 KB/s`），因此无论电脑、手机 AirPlay 还是 DLNA 播放都能准确识别。
* **10 分钟未使用自动熄灯 + 复播自动重亮**：连续 **600 秒（10 分钟）**流量低于 `12 KB/s` 时自动熄灭底灯并进入极低开销待机（`sleeping`）；此后任意设备再次播放音乐，约 **3 秒内**自动重新点亮多色呼吸。
* **重启自动复活**：由于不刷机无 root，R1 断电或整机重启后设备端底灯进程会退出。配合仓库中的看门狗 **v7**（`$enableAmbientLight = $true`），当电脑端 AirPlay 会话健康时，看门狗每 60 秒限时巡检一次底灯状态——发现进程因重启消失且用户未执行 `-Mode Off` 时，自动通过无线 ADB 补推并拉起脚本；若底灯处于 10 分钟休眠（`sleeping`）或手动关灯（`manual-off`），看门狗绝不干预。

```powershell
# 开启多色循环呼吸灯（默认 600 秒无播放自动熄灯、复播自动重亮；把 192.0.2.20:5555 换成你的 R1 地址）
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Rainbow

# 如需禁用闲置熄灯（常亮不休眠），传 -IdleTimeoutSeconds 0；也可自定义秒数与流量阈值
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Rainbow -IdleTimeoutSeconds 0
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Rainbow -IdleTimeoutSeconds 600 -IdleThresholdKBps 12

# 查询多色呼吸状态（含 PID、lit / idle-off 状态、已闲置秒数、实时流量）
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode RainbowStatus

# 其他模式：单色呼吸 / 常亮蓝 / 演示测试 / 手动关闭（手动关闭后看门狗不会自动重开）
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Breathe
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Steady
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Test -Seconds 15
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Off
```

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
3. **只在观察到默认输出变化时才发起 AirPlay 握手**——若启动时输出已经是 Stream 虚拟端点，它会一直卡在 `found ...; connecting` 而不发送 RTSP（接收端能看到 TCP 连接建立并分配端口，但收不到 OPTIONS，表现为 52244 上出现大量 TimeWait）；
4. **连不上 R1 时把 Windows 默认输出改回别的设备**——接收端崩溃后声音落到耳机，而且它之后不再自己发起握手。

仓库中的 [r1-audio-watchdog.ps1](r1-audio-watchdog.ps1) 是一个独立看门狗，配合 [set-default-audio.py](set-default-audio.py) 工作。

### 判定逻辑

看门狗每 6 秒一轮，先探测再决策，以区分「设备故障」与「用户主动切换」：

| 观察到的情况 | 动作 |
| --- | --- |
| 存在到 R1 RTSP 端口的已建立 TCP 连接 | 健康，不动作 |
| 无连接，且 R1 端口**不可达** | 判定接收端故障，通过无线 ADB 拉起（20 秒冷却） |
| 无连接，端口可达，用户**不在** R1 | **完全静默**：不唤醒、不重启。仅当程序已死才重启，并在启动后把输出恢复为用户原设备 |
| 同上，但程序日志显示输出是**程序自己**从 R1 挪走的 | 记下来；接收端恢复后，若输出仍停在它挪去的那台设备上，切回 R1 |
| 无连接，端口可达，用户在 R1，程序已死 | 重启 Stream，启动后仍无会话再切换一次输出 |
| 无连接，端口可达，用户在 R1，程序存活 | 先切换一次输出（约 2 秒见效），一轮（6~8 秒）没恢复就重启，重启后仍无会话再切换一次，然后按 60 秒冷却重试 |

**「用户在 R1」的定义**：Console 与 Multimedia 两个角色都指向 Stream 虚拟端点。这两个角色承载播放音频；Communications 常被通话类软件单独控制，不作为判断依据。

要点：

* **R1 地址与 RTSP 端口不写死**，从程序日志的 `session up … (RTSP)` 行解析，接收端重启换端口也能跟上。
* **当前输出直接读 Windows**（`set-default-audio.py --get-all`），不依赖程序日志——程序不记录输出变化时，日志里最后一条记录会过期，早期版本因此会在输出其实在 R1 时误判为「用户切了耳机」而永久让路。
* **绝不抢走你正在用的设备**。Stream To Speaker 启动时必定把 Windows 默认输出指向自己的虚拟端点，所以「重启程序」这个动作本身就可能把耳机抢走。看门狗因此只在确认你就在 R1 时才自愈；你用耳机时它保持静默，程序死了才会重启，并且**重启后立刻把 Console 与 Multimedia 恢复为你的设备**（程序一接管输出就恢复，通常不到 1 秒）。读不到输出状态时同样静默——宁可不自愈也不猜。
* **程序把声音挪走后拉回来**。Stream To Speaker 只在日志里记录它自己改默认输出的动作（`Windows' output is now {…} for [Console, Multimedia]`），你手动切换时这行之前紧跟着 `giving the sound back`。据此可以区分两者：程序连不上 R1 而回退到耳机时，看门狗会记下这件事，等接收端恢复后把输出切回 R1，会话随之重建。为了不抢耳机，这条还有一道保险——看门狗必须先见过你在 R1 上（会话正常或读到输出在 R1）才会拉回；你本来就在耳机上时一律不动。
* **唤醒机制**：针对上面第 3 类问题，恢复顺序必须是「先启动程序、再切换输出」，反之无效。唤醒只在用户本来就在 R1 时执行，并且只切换 Console 与 Multimedia，不改 Communications。
* **多机 / 手机礼让与主副机隔离（v9）**：支持显式角色参数 `-Role Primary | Secondary`（默认 `Primary`）。`Secondary`（副机）模式下只要本机用户不在 R1 上即彻底静默，绝不开机抢连、不拉起未运行的 Stream、不探测/重启 R1 接收端、不发 ADB。无论主副机，在执行任何影响 R1 的动作（重启程序、唤醒、拉回输出、重启接收端）前均通过带 `PROBE_OK` 哨兵的四态检查（`Occupied / Free / Unknown / Disabled`）：已被局域网内**另一台电脑或手机**占用、或 ADB 查询失败（`Unknown`）时均采取保守礼让，不盲目动手；遇到无线 ADB 缓存 `device offline` 时自动先 `disconnect` 再 `connect` 重试。
* **自动高优先级（v8/v9）**：看门狗自动将 `stream-to-speaker.exe` 设为 `High` 进程优先级，配合下面的 Windows DSCP 46 QoS 策略减轻网络/CPU 突发时的音频抖动。
* Stream To Speaker 的安装路径自动探测（默认 Program Files 与 D:\ 盘均会尝试）；Stream 虚拟端点 GUID 按名称自动探测，之后每分钟复查一次（驱动重装后 GUID 会变）。需要按你的设备改的只有 `$playerArgs` 中的扬声器名称和作为回退用的 `$defaultR1Ip`。

### 实测结果

* 手动杀掉全部进程后约 **12 秒**恢复会话（典型 12~15 秒，最坏约 20 秒）。
* 模拟 R1 接收端崩溃（`am force-stop com.droidlogic.mediacenter`）后 **2~3 秒**自动恢复，音频未回退到耳机。
* **接收端持续不可用 10 秒**（连续强停）：程序把声音回退到耳机，接收端恢复后看门狗自动把三个角色切回 R1，会话重建——声音在耳机上停留约 **17 秒**，全程无人工干预。
* **戴着耳机时程序崩溃**：看门狗重启程序，播放角色在 R1 上只停留**不到 1 秒**就被恢复为耳机，三个角色均未被抢走（早期版本约 10 秒）。
* **戴着耳机且程序正常**：观察 45 秒，看门狗零动作。
* 切回 R1 虚拟扬声器后 **2 秒**内重建会话。
* 把 Communications 单独设在耳机上执行 `--wake`：Console/Multimedia 切走再切回并重建会话，Communications 全程不动。

### 部署

把仓库中的 [r1-audio-watchdog.ps1](r1-audio-watchdog.ps1)、[set-default-audio.py](set-default-audio.py)、[r1-light-control.ps1](r1-light-control.ps1)、[r1-color-breathe.sh](r1-color-breathe.sh) 和 [r1-takeover.ps1](r1-takeover.ps1) 放到同一目录（例如 `D:\Stream To Speaker\scripts\`），按需把看门狗脚本里的 `$defaultR1Ip` 改为你的 R1 地址、`$playerArgs` 里的扬声器名称改为你的名称（不需要底灯联动时可将 `$enableAmbientLight` 设为 `$false`）。

用任务计划程序创建「登录时」触发的任务（只限当前用户会话），允许失败后每 1 分钟重启（上限 999 次）且无执行时限，这样看门狗自身异常也能被调度器拉起。可在 PowerShell 中一键注册与本机一致的守护任务：

```powershell
$watchdog = 'D:\Stream To Speaker\scripts\r1-audio-watchdog.ps1'
# 主力机（单机默认）不加 -Role；如果是局域网第二台副机，在 -File 后面加上 -Role Secondary
$action   = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$watchdog`""
$trigger  = New-ScheduledTaskTrigger -AtLogOn
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -RestartInterval (New-TimeSpan -Minutes 1) -RestartCount 999
Register-ScheduledTask -TaskName 'R1 Audio Watchdog' -Action $action -Trigger $trigger -Settings $settings -Force
Start-ScheduledTask 'R1 Audio Watchdog'
```

动作日志在 `%LOCALAPPDATA%\StreamToSpeaker\watchdog.log`。**排查时不要用会持续读取该日志的脚本去盯它**：日志文件被别的进程反复读取期间，看门狗的写入会失败（它会把这些行留在内存里，下一次写日志时补上，但你会晚看到）。直接看文件、或停掉任务再看即可。

看门狗依赖 Python 3（调用 `set-default-audio.py`）与 platform-tools（`adb`，用于接收端恢复、多机礼让与底灯复活）。缺少任一项时看门狗仍会运行，只是对应能力被禁用并写入日志。adb 命令都带时限（R1 断电时 `adb connect` 会阻塞约 20 秒，否则会拖住整个循环）。**含中文注释的 `.ps1`（`r1-audio-watchdog.ps1`、`r1-voice-control.ps1`）请保持单层 UTF-8 BOM 编码**——PowerShell 5.1 会把无 BOM 的 UTF-8 中文按 GBK 读取，导致解析失败；纯 ASCII 的 `.ps1`（`r1-light-control.ps1`、`r1-takeover.ps1`）有无 BOM 均安全；仓库已配置 `.gitattributes` 锁定 `.sh` 为纯 LF。

## 多台电脑 / 手机共用 R1（防互抢与一键接管）

当同一局域网有多台 Windows 电脑（或电脑 + 手机）共用一台 R1 时，按以下组合即可彻底杜绝互抢卡顿：

1. **所有电脑部署看门狗 v9，并明确区分主副机角色**：
   * **主力机**：正常注册看门狗（默认 `-Role Primary`）与登录 30 秒自连任务（`Phicomm R1 Audio`）。
   * **副机**：**不要**注册开机自连任务，并在看门狗计划任务参数末尾加上 **`-Role Secondary`**（副机在用户不在 R1 上时彻底静默，不会开机或崩后抢连，也不会越权动 R1 接收端）。
   * 两台电脑在 Stream To Speaker 的 `Settings` 中均勾选 **`Switch back to this PC after 30 minutes with nothing playing`**（长时间离开后自动交出 R1，同时避免短暂停歌被频繁踢出）。
2. **跨机切换用一键接管脚本 [r1-takeover.ps1](r1-takeover.ps1)**：
   * 从电脑 A 换到电脑 B 时，无需回电脑 A 手动断开，在电脑 B 直接运行（默认一键直接接管；如希望在对方正在播音时先按 Y/N 确认，可加 `-ConfirmTakeover`）：

```powershell
# 自动从 Stream 日志识别 R1 地址（首次或日志为空时可加 -Target 192.0.2.20:5555）
.\r1-takeover.ps1
```

   * 若 R1 空闲则直接切到本机建连（~2 秒）；若正被另一台设备占用，脚本会先醒目提示当前占用 IP，再通过 ADB 快速重启 R1 接收端清场（跳过 20 秒冷却期）并立即由本机接管（~4 秒），原电脑的 v9 看门狗检测到新主人 IP 后自动礼让，不会反抢。

## 抗流量波动防卡顿优化（QoS + 高优先级）

R1 硬件仅支持 2.4 GHz Wi-Fi（约 72 Mbps），而 AirPlay `300 ms` 缓冲距离 R1 协议下限 `250 ms` 仅留有 `50 ms` 抖动余量。当电脑突发大流量下载/传输时，默认 Best Effort 队列会把每 8 ms 一帧的 UDP 音频包挤在后面排长队，表现为卡顿数秒后恢复。

### 1. 给 `stream-to-speaker.exe` 配置 Windows DSCP 46 (EF) 最高音频优先级（零延迟代价）

以**管理员身份**运行 PowerShell（Windows 10/11 专业版、企业版、工作站版适用；非域环境必须写 `Do not use NLA = 1` 策略才会真正打标生效）：

```powershell
# 1) 允许非域 Windows 对本地 QoS 策略生效 DSCP 打标
New-Item -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\QoS' -Force | Out-Null
New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\QoS' `
    -Name 'Do not use NLA' -Value '1' -PropertyType String -Force | Out-Null

# 2) 给 stream-to-speaker.exe 所有出站 UDP/TCP 流量打上 DSCP 46 (EF / WMM AC_VO 语音最高队列)
Remove-NetQosPolicy -Name 'Phicomm R1 Audio Stream To Speaker' -Confirm:$false -ErrorAction SilentlyContinue
New-NetQosPolicy -Name 'Phicomm R1 Audio Stream To Speaker' `
    -AppPathNameMatchCondition 'stream-to-speaker.exe' `
    -IPProtocolMatchCondition Both -NetworkProfile All -DSCPAction 46
```

* 撤销命令：`Remove-NetQosPolicy -Name 'Phicomm R1 Audio Stream To Speaker' -Confirm:$false`
* 搭配看门狗 v9 内置的 `High` 进程优先级，以及路由器保持 **WMM 开启**、2.4 GHz 频宽设为 **20 MHz**，可让音频包在大流量突发时直接插队发出。

### 2. 缓冲余量权衡（如重度 Wi-Fi 环境下仍偶发卡顿）

* 优先保持 **`300 ms`** + 上述 QoS 策略；
* 若主要听歌且网络波动较大，可在 Stream 面板点 4 次 **Add 25 ms**（调至 `400 ms`，抖动安全垫由 `50 ms` 翻 3 倍至 `150 ms`），或纯听歌时切到 **`Steadier`**（2000 ms）。

## 故障排查

以下问题均在本设备实测遇到过，与语音唤醒是否关闭无关：

* **测试音频无声且程序随即消失**：用**单声道或非 44.1 kHz 立体声**的 WAV 触发播放会让 Stream 静默退出（测试音频务必用 44.1 kHz 立体声）。
* **切换输出设备时程序崩溃并弹「stopped because of an error」**：实测切换默认输出（如插拔耳机）可触发 0xC0000005 / 0xC0000374 崩溃，且其内置守护可能就此「giving up」不再拉起。部署上面的看门狗即可自动恢复；崩溃弹窗可点 Close 关闭。
* **没动任何设置，声音却「自动切到耳机」，手动切回过一会又变回耳机**：这不是切换问题，而是 R1 接收端崩溃的连锁反应。`com.droidlogic.mediacenter` 在 ART 垃圾回收中发生 native crash（`SIGSEGV in MarkSweep::MarkRootsCheckpoint`，属 Android 5.1 的 GC 缺陷，与隐藏语音包无关）后，Android 对连续崩溃 2 次的 Service 记录 `crashed 2 times, stopping` 并**不再重启它**，RAOP 端口随之永久消失，Stream 的重连全部被拒（`os error 10061`），音频只能回退到物理耳机。手动切回 R1 会立刻再次失败，所以表现为「反复跳回耳机」。看门狗会探测端口可达性并通过 ADB 拉起接收端（实测 2~3 秒恢复）；接收端恢复后，它会识别出输出是程序自己挪走的，并把声音切回 R1，不需要你手动切。
* **声音在 R1 上、程序也在跑，却没有声音**：多数是上面第 3 类问题（卡在 `connecting`）。看门狗会先切换一次输出，一轮没恢复就重启程序，重启后仍无会话再切换一次。依据是一次 124 秒的中断记录：会话被程序拆除后，+11 秒和 +39 秒的两次切换都没生效，重启程序后的切换才生效，所以切换一次无效就不该再等第二次。这种状态无法按需复现（两天日志里只出现过一次，30 分钟节点上守候复现失败），这条流程只能按现有证据设计。
* **戴着耳机时声音突然跑到 R1 音响**：若看门狗日志里出现 `restarting stream-to-speaker`，那是它造成的。Stream To Speaker 启动时必定把 Windows 默认输出指向自己的虚拟端点，因此「重启程序」本身就可能抢走耳机；早期版本的看门狗在「程序不在运行」时无条件重启，没有检查你正在用什么设备，也没有在重启后恢复输出。v4 已修复：用户不在 R1 时看门狗完全静默，程序死了才重启并立刻把 Console 与 Multimedia 恢复为你的设备。
* **接收端崩溃后不会自愈，只能从外部拉起**：`.airplay.AirPlayService` 未导出，shell 直接 `am startservice` 会报 `Requires permission not exported from uid 10009`。可行的方式是 `am start -n com.droidlogic.mediacenter/.MediaCenterActivity`，它会重新绑定 AirPlay/DLNA/daemon 全部服务。看门狗用的就是这条命令。
* **程序启动后一直卡在 `found ...; connecting`，R1 完全没有声音**：这是 Stream To Speaker 0.2.0 的两类行为——一是它只在观察到 Windows 默认输出**发生变化**或收到**非静音的 44.1 kHz 立体声音频流**（`driver: stream start`）时才发起 AirPlay 握手（纯零静音音频不会触发）。若启动时输出已经是 Stream 虚拟端点且当前无音乐播放，它会保持等待；播放正常音频或把输出切到别的设备再切回（`set-default-audio.py --wake`）即可在约 0.3~2 秒内建连，看门狗在检测到「输出在 R1 却无会话」时也会自动唤醒。
* **用 COM 设置默认音频设备时报 `E_NOINTERFACE (0x80004002)`**：网上广泛流传的 IPolicyConfig IID `{f8679f50-850a-41cf-bc95-28508e9f9f31}` 是错的，在 Windows 10 22H2 (build 19045) 上必然失败。正确值是 `{f8679f50-850a-41cf-9c72-430f290290c8}`；CLSID `{870af99c-171d-4f9e-af0d-e63df40c2bc9}` 无误（用 IUnknown 查询可验证 CLSID 是否有效）。另外必须先 `CoInitialize`，否则报 `CO_E_NOTINITIALIZED (0x800401F0)`。
* **Windows 明明在渲染、R1 却无声且流量只有静音水平**：采集侧卡死。重启 Windows 音频服务再重启 Stream 实例可恢复：

  ```powershell
  Restart-Service Audiosrv -Force
  ```

* **第三方接收器实测结论**：AirPin LITE（com.waxrain.airplayer v5.7.1，minSdk 14，厂商签名）在 R1 上 mDNS 通告与 RTSP 握手正常，但内部播放器报 `Error (-10000,0)`，AirPlay 与 DLNA 两条路径都无法实际出声，且关键设置被付费墙锁定，判定该固件上不可用。继续用原厂接收端即可。
* 程序的历史崩溃率较高（旧实例累计自动重启数百次），配合上面的看门狗可把中断控制在十几秒内。

## 用手机实测出声延迟

1. 双击 [latency-test.html](latency-test.html)，在电脑的 Edge 或 Chrome 打开。
2. 手机靠近 R1，用普通视频模式以 **60 帧/秒**拍到电脑屏幕和 R1 的声音。把闪光区完整置于画面内。
3. 点「开始测试」，录完四次闪光和提示音。**把视频传到电脑时务必使用无压缩原文件传输**（实测压缩传输工具会把 60 fps HEVC 压成 30 fps H.264 并引入约 30 ms 的帧时间戳偏移）。
4. 用能查看原始音视频帧时间戳的工具（如 `ffprobe` + `ffmpeg -af ashowinfo` 校验 AAC edit-list 裁切后的音频首帧 PTS）打开原片，逐组取音频起点减去首个白屏帧时间，再取中位数和范围。60 帧/秒时单帧约 16.7 毫秒，摄像头滚动快门、屏幕刷新和麦克风距离也会引入固定偏差。

### 本机真 4K 60 fps 实测参考（Stream To Speaker 0.2.0 → 固件 3448）

| 配置同步锚点 (`sync anchor`) | 窄带起点 − 首帧白闪（中位数 / 范围） | 扫频匹配滤波 − 首帧白闪（中位数 / 范围） | 结论 |
| --- | --- | --- | --- |
| **`300 ms`** (`13230` 采样，默认 `short`) | `529.1 ms`（`494.8–536.3`，稳态后三组 `527.8–536.3`） | **`515.8 ms`**（`492.5–522.5`） | **推荐锁定**，最稳且不慢于低档 |
| **`275 ms`** (`12127` 采样，`delay_change_ms=-25`) | `547.3 ms`（`543.7–553.6`） | **`530.9 ms`**（`526.1–537.6`） | 无延迟收益 |
| **`250 ms`** (`11025` 采样，`delay_change_ms=-50`) | `534.9 ms`（`533.7–535.6`） | **`532.8 ms`**（`532.0–533.6`） | R1 协议硬下限，无延迟收益 |
| **`150 ms`**（尝试 `delay_change_ms=-150`） | 未放行 | 未放行 | R1 `RECORD Audio-Latency: 11025` 强制夹死在 250 ms，软件延迟引擎 1.5 秒后自动弹回 `-50 ms` 并重连 |

因此，在保留 R1 原厂固件与无线 AirPlay 路径下，保持 **Less delay / 300 ms** 即可达到该链路的实测最佳延迟表现。

## 许可

本仓库中的脚本、测试页面和文档采用 [MIT 许可证](LICENSE)。Stream To Speaker 由上游单独分发并适用其许可证。 [上游已发布二进制许可](https://github.com/Mihonarium/StreamToSpeaker/blob/v0.2.0/LICENSE-BINARIES.md)

