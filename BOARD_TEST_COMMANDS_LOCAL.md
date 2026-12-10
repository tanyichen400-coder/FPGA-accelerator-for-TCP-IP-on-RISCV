# V40 FPGA 实板测试命令（本地配置）

本文是本地演示补充文档，保留原 `BOARD_TEST_COMMANDS.md`。
来源：[上游 BOARD_TEST_COMMANDS.md](https://github.com/zhengruli20030905-collab/FPGA-accelerator-for-TCP-IP-on-RISCV/blob/main/BOARD_TEST_COMMANDS.md)。
本地路径、COM6 和演示参数依据实际使用配置整理；测试脚本参数已与本地工程核对。本文整理不代表重新完成了实板测试。

## 1. 打开工程

在运行测试的 PowerShell 窗口执行：

```powershell
$r = 'E:\Dissertation\FPGA-accelerator-for-TCP-IP-on-RISCV'
Set-Location $r
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
```

执行策略设置只对当前 PowerShell 进程有效。以下 `./scripts` 对应的命令均从此工程根目录运行。PowerShell 多行命令中的反引号必须是行末最后一个字符。

## 2. 下载 SOF

在 Quartus Programmer 中选择以下文件并完成下载：

```text
E:\Dissertation\FPGA-accelerator-for-TCP-IP-on-RISCV\board\output_files\de2_115_v40_25mhz_tcp_zero_copy_time_limited.sof
```

相对于工程根目录的路径为：

```powershell
$sof = '.\board\output_files\de2_115_v40_25mhz_tcp_zero_copy_time_limited.sof'
Test-Path -LiteralPath $sof
```

返回 `True` 仅表示文件存在，不表示 FPGA 已完成下载。

## 3. 网络配置

将连接开发板的 PC 以太网网卡配置为以下静态地址，再进行测试：

| 项目 | 配置 |
| --- | --- |
| PC IPv4 | `192.168.1.10` |
| 子网掩码 | `255.255.255.0` |
| FPGA IPv4 | `192.168.1.50` |
| FPGA UDP 服务/控制端口 | `1234` |
| FPGA TCP 端口 | `5001` |
| UDP TX-only 的 PC 接收端口 | `4321`（脚本默认 `ListenPort`） |

## 4. UART 独立监控窗口

另开一个 PowerShell 窗口。先查询可用串口：

```powershell
[System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object
```

本地配置为 `COM6`、`115200` 波特率、`None` 奇偶校验、`8` 数据位、`One` 停止位。若重新插拔后端口变化，将下面的 `COM6` 改为设备管理器或查询结果中的实际串口。

```powershell
$uart = New-Object System.IO.Ports.SerialPort COM6,115200,None,8,One
try {
    $uart.Open()
    while ($true) {
        Write-Host -NoNewline ($uart.ReadExisting())
        Start-Sleep -Milliseconds 100
    }
}
finally {
    if ($uart.IsOpen) { $uart.Close() }
    $uart.Dispose()
}
```

按 `Ctrl+C` 停止。此代码只显示 UART，不自动保存日志；正式结果应另外保留基线和最终快照。同一串口不要同时被多个监控程序占用。

## 5. 拨码开关与复位

共同配置：`SW0=1`（SGDMA）、`SW5=1`（硬件校验和）、`SW1=0`（关闭 profiling），测试准备阶段 `SW2=0`。

模式位顺序固定为 **SW6:SW4:SW3**：

| 模式 | SW6:SW4:SW3 | SW6 | SW4 | SW3 |
| --- | --- | --- | --- | --- |
| UDP / TCP Echo | `000` | 0 | 0 | 0 |
| UDP RX-only（FPGA 接收） | `001` | 0 | 0 | 1 |
| UDP TX-only（FPGA 发送） | `010` | 0 | 1 | 0 |
| TCP TX-only（FPGA 发送） | `011` | 0 | 1 | 1 |
| TCP RX-only（FPGA 接收） | `100` | 1 | 0 | 0 |

1. 设好模式以及 SW0、SW1、SW5，保持 SW2=0，按 **KEY0** 复位，并从 UART 确认模式和配置。
2. 运行相应测试脚本。脚本提示开始时，将 **SW2=1**，等待 UART 显示 **ACTIVE**，再在测试窗口按回车。
3. 测试流量结束后，按脚本提示将 **SW2=0**，等待 **FINAL SNAPSHOT**，保留快照并按提示继续。

修改 SW0、SW1、SW3、SW4、SW5 或 SW6 后需按 KEY0 使配置生效。单独切换 SW2 不需要复位；采集最终快照之前不要复位，否则会丢失该轮计数。没有交互提示的基础连通性命令无需等待回车。

## 6. 基础连通性与 UDP Echo

选择 `000`，按 KEY0 并核对 UART。

```powershell
ping.exe -4 -n 4 192.168.1.50

& .\scripts\run_v40_board_udp_boundary.ps1 `
  -TargetIp 192.168.1.50 -Port 1234

& .\scripts\run_v40_board_udp_echo.ps1 `
  -TargetIp 192.168.1.50 -PayloadBytes 1472 `
  -RatePps 100 -DurationSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE -FullPayloadCheck
```

## 7. UDP RX-only 演示

选择 `001`，按 KEY0 并核对 UART。

```powershell
& .\scripts\run_v40_board_udp_rx_only.ps1 `
  -TargetIp 192.168.1.50 -PayloadBytes 1472 `
  -RatePps 3600 -DurationSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE
```

PC 发包数量不能单独证明 FPGA 全部接收。应对比 UART 基线与最终快照的 `UDP_SINK`、`UDP_RX_BYTES` 增量。

## 8. UDP TX-only：PC 端完整校验对照

选择 `010`，按 KEY0 并核对 UART。现场演示可先运行不带 `-FullPayloadCheck` 的版本：

```powershell
& .\scripts\run_v40_board_udp_tx_only.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 `
  -ExpectedPayloadBytes 1472 -DurationSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE
```

需要对照 PC 完整载荷校验时，重新准备一轮并运行：

```powershell
& .\scripts\run_v40_board_udp_tx_only.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 `
  -ExpectedPayloadBytes 1472 -DurationSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE -FullPayloadCheck
```

去掉此参数只关闭 **PC 端逐字节完整载荷校验**，不会关闭 FPGA 硬件校验和；SW5 仍为 1。脚本仍检查包长、标记和序列字段，并统计重复、乱序及序列缺失。关闭完整校验可能降低 PC 接收开销，但不保证零丢包，也不能将其结果表述为完整载荷校验通过。对比时应注明校验条件。

## 9. TCP 测试

每次切换模式后按 KEY0，核对 UART，再按脚本提示操作 SW2。

TCP TX-only：模式 `011`。

```powershell
& .\scripts\run_v40_board_tcp_tx_only.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 `
  -Port 5001 -ChunkBytes 1460 -DurationSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE -FullPayloadCheck
```

TCP RX-only：模式 `100`。

```powershell
& .\scripts\run_v40_board_tcp_rx_only.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 `
  -Port 5001 -ChunkBytes 1460 -BatchChunks 32 `
  -DurationSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE
```

用 UART `TCP_RX` 基线/最终增量确认板端接收字节；此模式不应出现应用层回显载荷。

TCP Echo：模式 `000`。

```powershell
& .\scripts\run_v40_board_tcp_echo.ps1 `
  -TargetIp 192.168.1.50 -Port 5001 `
  -Iterations 1000 -PayloadBytes 256 `
  -IoMode SGDMA -ChecksumMode HARDWARE

& .\scripts\run_v40_board_tcp_echo_throughput.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 `
  -Port 5001 -ChunkBytes 1460 -WindowChunks 32 `
  -DurationSeconds 10 -DrainSeconds 10 `
  -IoMode SGDMA -ChecksumMode HARDWARE -FullPayloadCheck
```

## 10. TCP Zero-copy 生命周期压力测试

保持 Echo 模式 `000`：

```powershell
& .\scripts\run_v40_board_tcp_echo_lifetime_stress.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 `
  -Port 5001 -ChunkBytes 1460 -WindowChunks 32 `
  -RoundSeconds 10
```

结束后对照上游要求检查最终 UART 快照：

```text
TCP_ZEROCOPY COPY_FALLBACK=00000000 COPY_BYTES=00000000
TCP_OWNER CURRENT=00000000 ACKQ_CURRENT=00000000
TCP_OWNER_SAFETY FREE_BEFORE_ACK=00000000
TCP_OWNER_SAFETY PAYLOAD_STABILITY=00000000 CONSISTENCY=00000000
```

## 11. 完整测试流程与时长

简短验收流程：

```powershell
& .\scripts\run_v40_board_acceptance.ps1 `
  -BoardIp 192.168.1.50 -LocalIp 192.168.1.10 -Short
```

完整流程移除 `-Short`。脚本会在需要修改拨码开关及复位时暂停，应逐项遵循提示。

本地手动吞吐量示例使用 10 秒，便于现场演示。正式复现应对照原文档恢复其 60 秒时长及对应负载；`-RoundSeconds 10`、`-DrainSeconds 10` 不因演示时长而随意删除。

## 12. 结果位置

测试结果默认位于工程根目录下的 `./logs/physical_board`，即：

```text
E:\Dissertation\FPGA-accelerator-for-TCP-IP-on-RISCV\logs\physical_board
```

```powershell
explorer.exe .\logs\physical_board
```

每轮正式测试保存 PC 端 CSV/JSON/TXT，以及相应 UART 基线和 FINAL SNAPSHOT。记录模式、时长、负载、SGDMA/校验配置及是否启用 `-FullPayloadCheck`，避免把不同条件的结果混在一起。
