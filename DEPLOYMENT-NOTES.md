# 斐讯 R1 投音 — 运维注意事项

部署环境：副机 `192.168.123.92`（Windows 10 19045），R1 `192.168.123.79`，脚本目录 `C:\Program Files\Stream To Speaker\scripts\`

---

## ⚠️ 1. 手动启停 Stream 前，必须先停看门狗（最重要）

**现象**：手动启动 Stream 后，约 60 秒内会出现第二个 Stream 实例，两个实例同时抢音频驱动和 R1 的 RAOP 会话，表现为**剧烈卡顿**。

**原因**：看门狗 v9 的主循环按自己的进程检测逻辑判断"程序是否在运行"。手动用 `Start-Process` 拉起 Stream 时，看门狗可能仍判定为 `app not running`（`procs=0`），于是在 `$restartCooldownSeconds`（60 秒）冷却结束后再拉起一个。

**实测记录（2026-12-06 21:50–21:51）**：
```
21:50:13  手动启动 Stream A (pid 9040)
21:50:16  session up (~400 ms)          ← A 连上 R1
21:50:21  看门狗 v9 启动
21:51:20  看门狗: restarting stream-to-speaker (app not running, procs=0)
21:51:22  Stream B 启动 (pid 14804)     ← 看门狗又拉起一个
21:51:25  session up (~400 ms)          ← B 也连上 R1
```
日志中 `HTTP server listening on 5901` 重复出现，是两个实例抢端口的直接证据。

**正确操作顺序**：

```powershell
# 需要手动启停 Stream 时
Stop-ScheduledTask -TaskName 'R1 Audio Watchdog'
# ... 手动操作 Stream ...
Start-ScheduledTask -TaskName 'R1 Audio Watchdog'
```

**改 config.json 时尤其注意**：Stream 运行中会把内存里的配置写回磁盘，直接改文件会被覆盖。正确流程：

```powershell
Stop-ScheduledTask -TaskName 'R1 Audio Watchdog'
Get-Process stream-to-speaker | Stop-Process -Force
# 改 %APPDATA%\StreamToSpeaker\config.json
Start-Process 'C:\Program Files\Stream To Speaker\stream-to-speaker.exe' `
  -ArgumentList '--startup','--player','Airplay-r1','--no-discovery','--no-sendspin'
Start-ScheduledTask -TaskName 'R1 Audio Watchdog'
```

**检查是否出现重复实例**：
```powershell
Get-CimInstance Win32_Process -Filter "Name='stream-to-speaker.exe'" |
  Select-Object ProcessId,ParentProcessId,CommandLine
```
正常应只有 2 个进程：主进程 + `--watch <主进程pid>` 守护进程。出现 4 个就是重复了。

---

## ⚠️ 2. 排查卡顿：先排除重复实例，再怀疑网络

**教训（2026-12-06）**：曾把卡顿归因于"300ms 缓冲余量不足"，调高到 400ms 后卡顿依旧。真实原因是重复 Stream 实例。

**排查顺序**：
1. **先查重复实例**（见上）——最常见且最易误判
2. 再查 R1 会话占用方是否有多台机器同时连
3. 再看 `driver: stream start` / `stream stop` 是否异常频繁（正常应与会话数匹配）
4. 最后才考虑缓冲余量、QoS、无线参数

**注意历史日志会误导**：日志里的累计计数（如 `stream start` 60 次）混合了多次重启和看门狗 wake 动作，不能直接当作单次卡顿的证据。分析时只看**卡顿发生时间段**内的日志。

---

## ⚠️ 3. R1 不执行 AirPlay 音量指令（音量问题的根因）

**现象**：Windows 音量调到 2 声音仍然很大，只有调到 0 才静音。

**根因**：Stream 把 Windows 音量换算成 dB 通过 AirPlay 发给 R1，但**斐讯 R1（HappyCast 固件）根本没实现这个指令**，音量始终锁死在满格。

**实测数据（2026-12-07）**：

| Windows 音量 | Stream 发给 R1 | R1 实际音量 |
|---|---|---|
| 2 | -94.07 dB | **15 / 15（满格）** |
| 20 | — | **15 / 15** |
| 50 | — | **15 / 15** |
| 100 | — | **15 / 15** |

R1 侧 `dumpsys audio` 显示 `volume: 15` / `volume steps: 15`、`volume handling: PLAYBACK_VOLUME_VARIABLE(1)` —— Stream 以为自己在控制音量，R1 完全不响应。

**为什么设 0 会静音**：音量 0 时 Stream 干脆不发音频流，不是音箱调小了。

**排查方法**：
```powershell
$adb="$env:LOCALAPPDATA\Programs\platform-tools\platform-tools\adb.exe"
& $adb connect 192.168.123.79:5555
& $adb -s 192.168.123.79:5555 shell "dumpsys audio"
& $adb disconnect 192.168.123.79:5555
```
看 `Remote Volume State` 下的 `volume:` 与 `volume steps:`。

**结论**：
- `volume_limit`（音量上限）**无效** —— 它同样依赖发音量指令，且只能压上限，而问题在下限太响
- 必须在**信号进入 Stream 之前**衰减，即 Windows 音量合成器（右键任务栏音量图标 → 音量合成器 → 拉播放器滑块）
- 该方案走 Windows 原生感知曲线，0–100 每一格都细腻，且设置被系统记住

**注意**：`set-default-audio.py` **不支持 `--volume` 参数**，用该脚本调音量不会有任何效果（只有 `--roles` / `--wake` / `--get-all` / `--find` / `--alt`）。

---

## ⚠️ 4. 均衡器 Preamp 下限 -12 dB，且外部改配置会被覆盖

**当前方案**：均衡器 `enabled = true`、`preamp_db = -12.0`，Windows 音量 100。

**路径**：Stream 面板 → 斐讯R1 → **More tone controls...** → 均衡器 → **Preamp** 滑块（十段均衡器只调音色，不影响整体音量，勿动）。

**两个限制**：

1. **Preamp 滑块下限是 -12 dB**，拖到最左也是这个值，无法继续压低
   - 实测：写入 `-40.0` 后重启 Stream，落盘值变回 `-12.0`
   - UI 拖到最左后退出 Stream，落盘同样是 `-12.0`
2. **外部改 config.json 会被 Stream 覆盖**
   - Stream 启动时读 config.json，运行中在内存里改，退出或定期写回文件
   - 直接改文件后立刻重启 → 改动被丢弃（实测两次：-20 → -12、-40 → -12）
   - **调音量必须走 UI**，改配置文件无效

**持久化位置确认**：`preamp_db` 只存在于 `%APPDATA%\StreamToSpeaker\config.json`，注册表（`HKCU:\Software` 下无 StreamToSpeaker / Mihonarium 相关键）与其他文件均无第二份存储。Stream 自己的备份 `config.json.bak` 内容与主文件一致。

**音频链路**（为什么均衡器有效而音量指令无效）：
```
播放器 → [Windows 音量合成器] → Stream（均衡器 Preamp 衰减）→ R1（满格放大）
         ↑ 唯一有效手段          ↑ 次选，下限 -12 dB          ↑ 不听音量指令
```
R1 只是把收到的信号原样放大，所以**送进去的信号小，出来的声音就小**。

---

## 5. 缓冲设置与键名

当前配置：`delay_choice = "short"`（Less delay 基准 300ms）+ `delay_change_ms = 100` = **实际 400ms**

| 目标缓冲 | `delay_change_ms` |
|---|---|
| 250 ms | `-50`（R1 协议硬下限，低于会被强制弹回） |
| 275 ms | `-25` |
| 300 ms | 缺省 / `0` |
| **400 ms** | **`100`**（当前） |

- `delay_change_ms` 位于 `speaker_settings."airplay:72F76C0D5E79"` 下，与 `delay_choice` 同级
- 改完需重启 Stream 才生效
- 验证方式：日志中 `sync anchor N samples (~X ms) — configured X ms`

**其他相关键**：
- `switch_back_after_quiet`（顶层 bool）= 「30 分钟无播放切回本机」，缺省 false
- `sound_place.ways` = 传输方式（`AirPlayShort` / `AirPlaySteady`）

---

## 6. 备份文件

`%APPDATA%\StreamToSpeaker\` 下的 config.json 备份：
- `config.json.bak` — Stream 自己生成的备份（内容与主文件一致）
- `config.json.bak-20261206-211619` — v8 部署前
- `config.json.bak-20261206-213912` — 加 `switch_back_after_quiet` 前
- `config.json.bak-20261206-214924` — 加 `delay_change_ms` 前
- `config.json.bak-20261207-133213` — 启用均衡器前
- `config.json.bak-20261207-134352` — 均衡器改 -40 前（实际被 Stream 覆盖回 -12）

脚本备份：`_r1src\backup-v8-20261206-213417\`（v9 升级前的三个 ps1）

---

## 7. 常用检查命令

```powershell
# 看门狗状态与日志（读完即关，不要循环读取）
Get-ScheduledTask -TaskName 'R1 Audio Watchdog'
Get-Content "$env:LOCALAPPDATA\StreamToSpeaker\watchdog.log" -Tail 30

# 当前输出设备（roles 0/1 都指向 Stream 端点 = 本机在 R1 上）
& "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe" `
  "C:\Program Files\Stream To Speaker\scripts\set-default-audio.py" --get-all

# R1 的 RAOP 端口被谁占用（只读，会短暂 adb connect）
$adb="$env:LOCALAPPDATA\Programs\platform-tools\platform-tools\adb.exe"
& $adb connect 192.168.123.79:5555
& $adb -s 192.168.123.79:5555 shell "cat /proc/net/tcp /proc/net/tcp6 | grep -i :CC04"
& $adb disconnect 192.168.123.79:5555
```
52244 的十六进制是 `CC04`。查到 `ESTABLISHED`（state `01`）的对端 IP 即为当前播放方。

---

## 8. 副机行为约定

- **副机不设开机抢连**：`R1-Audio-Start` 保持 Disabled；Stream 自身无开机自启
- **看门狗以 `-Role Secondary` 运行**：本机不在 R1 上时彻底静默，不重启 Stream、不碰 R1 接收端、不碰 ADB
- **需要用 R1 时**：双击桌面 `接管斐讯R1.cmd`（参数已带 `-Target 192.168.123.79:5555`），主力机 v9 看门狗会自动礼让
- **桌面 `.lnk` 未能创建**：部署环境禁止 COM 实例化（WScript.Shell），用等效的 `.cmd` 代替
