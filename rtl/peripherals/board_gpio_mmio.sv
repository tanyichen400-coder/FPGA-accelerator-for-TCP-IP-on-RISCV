`include "soc_addr_map.svh"

// DE2-115 board GPIO MMIO.
//
// KEY reads return the raw board pins.  DE2-115 push-buttons are active-low, so
// a pressed key reads as 0 in this first bring-up version.
// simple_bus 先判断地址是否属于 GPIO，本模块再按具体地址选择红灯、绿灯、开关或按键。
module board_gpio_mmio(
    input clk,
    input rst_n,
    // 在 data_mem.sv 中，这两个端口分别接 board_mem_write 和 board_mem_read。
    // 只有 CPU 发出相应请求且总线选中 GPIO 时，对应的使能才为 1。
    input mem_write,
    input mem_read,
    // addr 决定访问哪个寄存器，din 是 CPU 写入 LED 的 32 位数据。
    input [31:0] addr,
    input [31:0] din,
    // 实板顶层已同步 18 个拨码开关。KEY[3:1] 还经过按键去抖，KEY[0] 同时用于系统复位。
    input [17:0] sw_in,
    input [3:0] key_in,
    output logic [17:0] ledr_out,
    output logic [8:0] ledg_out,
    // 读回值经 board_dout 送到 simple_bus 的多路选择器，再由 data_mem 采样。
    output logic [31:0] dout
);

    // 地址取自 soc_addr_map.svh。每个寄存器占一个 32 位访问位置，相邻地址相差 4 字节。
    // LEDR、LEDG、SW、KEY 的地址依次为 0x10002000、0x10002004、0x10002008、0x1000200C。
    localparam [31:0] BOARD_LEDR_ADDR = `SOC_BOARD_LEDR_ADDR;
    localparam [31:0] BOARD_LEDG_ADDR = `SOC_BOARD_LEDG_ADDR;
    localparam [31:0] BOARD_SW_ADDR   = `SOC_BOARD_SW_ADDR;
    localparam [31:0] BOARD_KEY_ADDR  = `SOC_BOARD_KEY_ADDR;

    // LED 输出寄存器可写也可读回。开关和按键由外部输入驱动，只有读使能。
    wire ledr_write;
    wire ledg_write;
    wire ledr_read;
    wire ledg_read;
    wire sw_read;
    wire key_read;

    // 第二次地址译码同时检查操作方向和完整地址。读 LEDR 时，ledr_write 仍为 0。
    assign ledr_write = mem_write && (addr == BOARD_LEDR_ADDR);
    assign ledg_write = mem_write && (addr == BOARD_LEDG_ADDR);
    assign ledr_read = mem_read && (addr == BOARD_LEDR_ADDR);
    assign ledg_read = mem_read && (addr == BOARD_LEDG_ADDR);
    // CPU 读 0x10002008 时，mem_read = 1 且地址匹配，只有 sw_read 为 1。至此，CPU 的读取请求已经精确定位到了拨码开关。
    assign sw_read = mem_read && (addr == BOARD_SW_ADDR);
    assign key_read = mem_read && (addr == BOARD_KEY_ADDR);

    // 写路径使用寄存器保存灯的状态。rst_n 拉低时异步清零，无需等待时钟上升沿。
    // 复位释放后，每个上升沿只更新写使能有效的那组灯，其余寄存器保持原值。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ledr_out <= 18'b0;
            ledg_out <= 9'b0;
        end else begin
            if (ledr_write) begin
                // 向 0x10002000 写 1 会把低 18 位整体写入，只点亮 LEDR[0]，其余红灯熄灭。
                ledr_out <= din[17:0];
            end

            if (ledg_write) begin
                // 绿灯只有 9 个，写入时只保留 din 的低 9 位。
                ledg_out <= din[8:0];
            end
        end
    end

    // 读路径是组合逻辑。根据读使能选择数据，用高位补零把不同宽度的信号扩展到 32 位。
    always @(*) begin
        if (ledr_read) begin
            // 读 LED 地址得到输出寄存器中保存的值。
            dout = {14'b0, ledr_out};
        end else if (ledg_read) begin
            dout = {23'b0, ledg_out};
        end else if (sw_read) begin
            // 大括号表示位拼接。高 14 位补 0，低 18 位保留开关状态，SW0 对应 dout[0]。
            // 若只打开 SW5 和 SW0，sw_in = 18'b000000000000100001; 读回 32 + 1 = 33（0x00000021）。
            dout = {14'b0, sw_in};
        end else if (key_read) begin
            // 按键低电平有效。四个按键都松开且输入稳定时，低 4 位为 1111，读回 0x0000000F。
            dout = {28'b0, key_in};
        end else begin
            // 没有命中任何读操作时输出 0，避免组合逻辑保留上一次的值。
            dout = 32'b0;
        end
    end

endmodule
