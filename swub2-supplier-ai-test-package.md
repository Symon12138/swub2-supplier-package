# SWUB2 供应商 AI 测试包（提示词 + 证据 + 判定标准）

日期：2026-12-14
设备：Farjar SWUB2AALS，`VID_231E` / `PID_0520`，序列号 `FJUSB`
固件回报：`SWUB2AALS|20260921|ef98df7104d41ed4ea8993f8d93788af`
下游：CFCA UKEY，`VID_287F`

本包用于：**你们那边人工复现不出来时，让你们的 AI 按同一套方法跑一遍。**

---

## 零、先说结论：我们测到了什么

| 编号 | 现象 | 稳定性 |
|---|---|---|
| P1 | 发送**一条** `DATA` 后，设备自身控制口失效，只能物理拔插恢复 | 4/4 |
| P2 | 发送**一条** `DATA` 后，下游设备停在「设备描述符请求失败」Problem 43 | 观察到 3 次 |
| T1 | `TRIGGER N` 的回包声明时长与实际不符（声明 99 秒，实际约 34.76 秒恢复） | 1 个有效样本，待复测 |

**我们要你们确认的是 P1 和 P2**，T1 次要。

---

## 一、为什么你们可能复现不了 —— 先排查这 6 项

我们和你们测的不是同一件事，最常见的原因就在下面。**请先自查，再跑测试。**

### 1. 串口参数

| 项 | 我们用的值 | 常见错法 |
|---|---|---|
| 波特率 | **115200** | 用 9600（我们早期也用过，现象不同） |
| 数据位 / 校验 / 停止位 | 8 / None / 1 | — |
| 流控 | **None** | 开了 RTS/CTS 握手 |
| DTR / RTS | **都置位** | 不设置（.NET 默认可能不同） |
| **命令结尾符** | **LF（`\n`，0x0A）** | 用 CRLF（`\r\n`）——这是我们踩过的坑 |

结尾符这一项尤其关键。固件接受 LF；用 CRLF 时行为可能不同。

### 2. 观测手段

**只看串口回包是测不出 P2 的。** `DATA` 有时候是正常回 `DATA mode` 的，然后下游才坏。

必须在 Windows 设备层查设备：

```powershell
# 下游设备正常时
Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE '%VID_287F%'"

# 下游变故障时，会出现这个占位 ID
Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE '%VID_0000&PID_0002%'"
```

`VID_0000&PID_0002` = Windows 读不到设备描述符时的占位符，DevMgr 里显示「未知 USB 设备（设备描述符请求失败）」，Problem Code 43。

### 3. 起点必须是「干净基线」

每次测试前**物理拔插通断器**，等下游设备重新枚举。三项都满足才算干净：

- `VID_287F` 节点存在
- `VID_0000&PID_0002` 节点不存在
- 串口能打开并回 `STATUS`

从脏状态开始，结果不可解释。

### 4. 观察窗口

我们见过「`DATA` 回包成功 → 约 1 秒后下游才掉 → 25 秒内变 Problem 43」。
**只等 1~2 秒就下结论会说"没问题"。** 我们的观察窗口是 30 秒。

### 5. 控制口要按「能不能重新打开」判，不是按「当时开着吗」判

故障有两种形态，都很隐蔽：

| 形态 | 表现 |
|---|---|
| A | `SerialPort.Open()` 报 `A device attached to the system is not functioning.` |
| B | `Open()` 成功、`Write()` 成功，但**读回 0 字节**，永远没有回包 |

形态 B 最容易漏判。判据必须是：**关闭后重新打开，再发 `STATUS`，能否收到回包。**

### 6. PnP 显示「正常」不等于端口可用

我们多次遇到：设备管理器里 `FJUSB` 和 `COM3` 都是 `Started`、无问题码，但 `Open()` 报设备无法工作。
**以串口能否打开并回包为准，不以设备管理器显示为准。**

---

## 二、提示词（直接复制给你们的 AI）

> 下面整段可以直接粘贴。它自包含，不依赖我们这边的任何文件。

````text
你是一名 Windows 平台测试工程师。任务：在一台接有 Farjar USB 通断器的 Windows 电脑上，
复现两个已知现象，并输出可核查的原始数据。

## 设备与环境

- 通断器：Farjar SWUB2AALS，USB VID_231E PID_0520，序列号 FJUSB
- 通断器在 Windows 里表现为一个 USB CDC 虚拟串口（COMx）
- 下游设备：CFCA UKEY，USB VID_287F PID_00FA，插在通断器的输出口
- 串口参数（必须完全一致）：
  - 115200 bps，8 数据位，无校验，1 停止位
  - 无流控（Handshake = None）
  - DTR = true，RTS = true
  - **命令结尾符 = LF（\n，0x0A），不是 CRLF**
- 权限：普通用户即可，不需要管理员

## 观测手段（必须用这三种，缺一不可）

1. 串口层：能否打开、能否写入、读回多少字节、回包内容
2. 设备层：`Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE '%VID_287F%'"` 的节点数
3. 故障层：`Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE '%VID_0000&PID_0002%'"`
   —— 出现即表示下游进入「设备描述符请求失败」（Problem 43）

**不要只看串口回包就下结论。** 我们确认过：`DATA` 可以正常回 `DATA mode`，之后下游依然会坏。

## 干净基线的定义

每次开始一个场景前，必须物理拔插通断器的 USB 线，等待 12 秒，然后确认三项同时成立：

- VID_287F 节点数 >= 1
- VID_0000&PID_0002 节点数 = 0
- 串口能打开，发 STATUS 能收到回包

任意一项不成立，就再拔插一次，直到三项都成立。基线不干净的结果不要记录。

## 场景 A：TRIGGER 能否可靠恢复下游

问题：发一条 TRIGGER N，下游是否断电并在 N 秒后恢复，且控制口仍然可用？

步骤：
1. 建立干净基线
2. 打开串口，发送 `TRIGGER 10`（结尾 LF），记录回包
3. 关闭串口
4. 之后每 150 毫秒采样一次 VID_287F 节点数，持续 35 秒，记录：
   - 下游在第几秒消失
   - 下游在第几秒恢复
   - 期间是否出现过 VID_0000&PID_0002
5. 35 秒后，重新打开串口，发 `STATUS`，记录能否收到回包
6. 若控制口仍可用，冷却 60 秒，重复第 2~5 步，共 3 轮
7. 若控制口失效，立即停止，这就是一条独立的失败证据

## 场景 B：一条 DATA 是否让控制口失效 / 下游损坏

问题：发一条 DATA，之后什么都不发，控制口和下游会怎样？

步骤：
1. 建立干净基线（必须是新的拔插）
2. 打开串口，发送 `DATA`（结尾 LF），记录回包（**可能没有回包**）
3. 关闭串口
4. **不要再发任何命令**，观察 30 秒，每 200 毫秒采样一次：
   - VID_287F 节点数
   - VID_0000&PID_0002 节点数
5. 30 秒后，重新打开串口，发 `STATUS`，判定控制口状态：
   - 能打开且收到回包 -> OK
   - 能打开但读回 0 字节 -> OPEN-BUT-SILENT
   - 打不开 -> OPEN-FAILED
6. 记录最终 VID_287F / VID_0000&PID_0002 节点数

## 禁止事项

- 不要切换波特率，全程 115200
- 不要测试命令解析、大小写、非法参数、POD / DEFAULT 配置
- 不要在场景 B 的观察窗口内补发任何命令（补发会掩盖故障）
- 不要用「设备管理器显示正常」作为通过依据

## 必须输出的内容

1. 一张表：每个场景每一轮一行，列：
   时间戳 | 命令 | 回包（原样，含 \r \n 转义） | 下游消失秒数 | 下游恢复秒数 | 是否出现 VID_0000 | 控制口最终状态 | 判定
2. 每轮完整的时间线采样（可以附表）
3. 一串口原文的取证：若设备还有其他端口，注明；若 `Open()` 失败，附完整异常文本
4. 结论：P1 / P2 各自「复现」还是「未复现」，未复现的写明你的操作与上述要求的差异

## 判定标准

场景 A：
- 3/3 轮下游都断电并恢复，且 3/3 控制口都 OK -> PASS
- 任一轮下游未恢复 -> FAIL-no-recovery
- 任一轮控制口非 OK -> 单独记为控制口失效

场景 B：
- 控制口 OPEN-BUT-SILENT 或 OPEN-FAILED -> 复现 P1
- 下游出现 VID_0000&PID_0002 -> 复现 P2
- 控制口 OK 且下游正常 -> 未复现（请说明操作差异）
````

---

## 三、配套脚本（可选，也可以让它自己写）

如果你们的 AI 需要一个现成的执行脚本，用同目录下的：

```
swub2-supplier-probe.ps1
```

```powershell
# 跑全部场景
powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1

# 只跑场景 A / 只跑场景 B
powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1 -Scenario A
powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1 -Scenario B

# 串口不是自动识别到的那个
powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1 -ComPort COM5
```

脚本会做什么：

- 自动从 `VID_231E` 找串口
- 每个场景开始前提示「拔插后按回车」，然后验证基线
- 全程 115200 / 8N1 / 无流控 / DTR+RTS / LF
- 每步记录时间戳、回包原文、下游节点数、故障节点数
- 结束时写 `swub2-probe-result.json`

脚本不会做什么：

- 不会改你们的系统设置
- 不需要管理员权限
- 不会测命令解析或配置类命令

---

## 四、我方实测证据

以下数据来自我们这台样机，供你们对照。

### 4.1 对照组：只发查询命令，8 次全部正常

```
2026-11-18  115200
方式：打开 → 发 STATUS → 读 → 关闭，重复 8 次
结果：8/8 收到回包，每次 41 字节
原文：\nCURRENT: DATA\r\nDEFAULT: DATA\r\nPOD: OFF\r\n
```

这条是为了排除「串口反复开关导致故障」的可能。

证据文件：`swub2-repro-matrix-115200.json`（VariantC）

### 4.2 P1 复现：一条 DATA 之后控制口失效

| 时间 | 命令 | 回包 | 之后 |
|---|---|---|---|
| 2026-11-18 10:43 | 先 `OFF` 再 `DATA` | 两条都正常回包 | 下一条 `STATUS` 报 `The port is closed.`；随后 `Open()` 报 `COM3 does not exist` |
| 2026-11-18 14:00 | 直接 `DATA` | `DATA mode` 正常 | `Open()` 报 `A device attached to the system is not functioning` |

`The port is closed.` 是句柄被系统撤销；`COM3 does not exist` 是端口本身消失。

### 4.3 P2 复现：一条 DATA 之后下游变 Problem 43

```
2026-11-18 10:44  健康基线
发 DATA（无回包）
25 秒内：USB\VID_287F&PID_0084\6&29351ac8&0&2
        -> USB\VID_0000&PID_0002\6&29351ac8&0&2
        Problem Code 43 (CM_PROB_FAILED_POST_START)
45 秒与随后 40 秒观察窗口内均未自行恢复
物理拔插后恢复
```

注意：**同一次运行里 `DATA` 是有正常回包的（`DATA mode`）**，25 秒后下游才失败。设备自己认为命令执行成功了。

证据文件：`swub2-data-transition-timing.json`、`swub2-recover-from-problem43.json`

### 4.4 OFF 对照：证明下游不会自己恢复

```
2026-11-18  健康基线
发 OFF  ->  回包 OFF mode
观察 50 秒  ->  下游全程不恢复
```

这条用来排除「OFF 自己有超时自愈」。之后发 `DATA`（回包 `DATA mode`），
控制口报 `A device attached to the system is not functioning`，`STATUS` 无法打开。

证据文件：`swub2-phase-l-off-only-115200-summary.json`

### 4.5 T1：TRIGGER 计时与实际不符

```
命令：TRIGGER 99     回包：OFF mode / Trigger scheduled in 99s
实际：约 0.84 秒离线，约 34.76 秒恢复
```

不是 99 秒。对照组 OFF 保持 50 秒不恢复，所以这不是 OFF 的自愈行为。

证据文件：`swub2-trigger-99-115200-full-20261117.json`

> 另注：一份标为 `TRIGGER 100` 的旧记录，实际 `TxHex` 发的是 `TRIGGER 99`，已作废，
> 不作为 100 秒档证据。

---

## 五、文档与实测不一致（也请一并确认）

1. `HELP` 写 `TRIGGER [N]`、`POD [N]`，方括号表示参数可选，但**实测不带参数会失败**。
2. `HELP` 写 `TRIGGER` 范围 1–65535，官方网页写 1–99、默认 5。**以哪份为准？**
3. 网页公开示例脚本只用 6 条命令，实机 `HELP` 返回 9 条（多 `POD` / `DEFAULT` / `VERSION`）。
   **出货固件与公开文档不是同一版本？有没有对应的固件说明？**

---

## 六、我们要你们回答的问题

1. 执行 `DATA` 时，固件是否会重新枚举自身的 USB（导致 CDC 断开）？
   如果是设计行为，断开时长应该是多少？
2. 为什么 `DATA` 之后 CDC 端点会长期不可用、必须物理断电才能恢复？
3. `TRIGGER N` 是固件内部完成 OFF→DATA 的吗？为什么 `TRIGGER` 走同一套切换，
   却不像 `DATA` 那样必然打死控制口？
4. 有没有固件更新或规避方式？

---

## 七、交付要求

请回传：

1. 上述「必须输出的内容」里的表格和时间线
2. `swub2-probe-result.json`（如果用我们的脚本）
3. 若未能复现：列出你们的操作与第一节 6 项排查清单里每一项的实际取值

我们不接受「我们这边测不出来」这样的结论。要么给出按同一方法复现的结果，
要么逐项说明你们的参数与第一节哪一条不同。
