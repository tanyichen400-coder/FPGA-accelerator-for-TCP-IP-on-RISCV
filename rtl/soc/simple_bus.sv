// 引入两份地址表。SoC 通用地址和 DMA 地址分别定义在下面两个头文件中。
`include "soc_addr_map.svh"
`include "dma_addr_map.svh"

// REAL/SOC-STRUCTURE
//
// simple_bus owns only address decode, peripheral request strobes, and the
// read-data mux. Peripheral state and transaction sequencing stay in the
// selected endpoint. It represents the small SoC interconnect concept:
//   - low 128 KiB RAM
//   - high-address UART MMIO
//   - high-address timer MMIO
//   - board GPIO MMIO
//   - PHY MDIO MMIO
//   - TSE wrapper CPU-facing MMIO/CSR staging window
//
// Writes to unmapped addresses are ignored. Reads from unmapped addresses
// return zero. The optional warning below is simulation debug only.
// 读开关的信号路径  CPU 给出地址 → 选中 GPIO → 发出读使能 → 选回开关值。（定义总线接口）
module simple_bus(
    input clk,
    input rst_n,
    // CPU 访存阶段给出的读写选通。addr 是字节地址，写数据 din 由 data_mem 直接接到各设备。
    input mem_write,
    input mem_read,
    input [31:0] addr,
    // 各设备返回的 32 位数据。以 board_dout 为例，它是 GPIO 的输出，也是总线的输入。
    input [31:0] ram_dout,
    input [31:0] uart_dout,
    input [31:0] timer_dout,
    input [31:0] board_dout,
    input [31:0] mdio_dout,
    input [31:0] tse_dout,
    input [31:0] dma_dout,
    // 每个设备有独立的读写使能。只有地址命中且 CPU 发出相应请求时，使能才为 1。
    output dma_mem_write, output dma_mem_read,
    output logic ram_mem_write,
    output logic ram_mem_read,
    output logic uart_mem_write,
    output logic uart_mem_read,
    output logic timer_mem_write,
    output logic timer_mem_read,
    output logic board_mem_write,
    output logic board_mem_read,
    output logic mdio_mem_write,
    output logic mdio_mem_read,
    output logic tse_mem_write,
    output logic tse_mem_read,
    // 读回通道接到 data_mem 的 bus_dout。由 data_mem 采样并通过 rsp_valid 通知 CPU。
    output logic [31:0] dout
);

    // localparam 定义模块内部使用的地址常量。用范围译码时，起始地址包含在内，结束地址不包含。
    localparam [31:0] DATA_RAM_START_ADDR = `SOC_DATA_RAM_START_ADDR;
    localparam [31:0] DATA_RAM_END_ADDR   = `SOC_DATA_RAM_END_ADDR;
    localparam [31:0] UART_TX_DATA_ADDR   = `SOC_UART_TX_DATA_ADDR;
    localparam [31:0] UART_STATUS_ADDR    = `SOC_UART_STATUS_ADDR;
    localparam [31:0] UART_CTRL_ADDR      = `SOC_UART_CTRL_ADDR;
    localparam [31:0] UART_TX_LEVEL_ADDR  = `SOC_UART_TX_LEVEL_ADDR;
    localparam [31:0] TIMER_COUNTER_ADDR  = `SOC_TIMER_COUNTER_ADDR;
    localparam [31:0] TIMER_COMPARE_ADDR  = `SOC_TIMER_COMPARE_ADDR;
    localparam [31:0] TIMER_STATUS_ADDR   = `SOC_TIMER_STATUS_ADDR;
    localparam [31:0] MDIO_BASE_ADDR      = `SOC_MDIO_BASE_ADDR;
    localparam [31:0] MDIO_END_ADDR       = `SOC_MDIO_END_ADDR;
    localparam [31:0] BOARD_BASE_ADDR     = `SOC_BOARD_BASE_ADDR;
    localparam [31:0] BOARD_END_ADDR      = `SOC_BOARD_END_ADDR;
    localparam [31:0] TSE_BASE_ADDR       = `SOC_TSE_BASE_ADDR;
    localparam [31:0] TSE_END_ADDR        = `SOC_TSE_END_ADDR;

    // 第一步，根据 addr 选择目标模块。即使没有读写请求，地址匹配时对应的 *_sel 也会为 1。
    wire ram_sel;
    wire uart_sel;
    wire timer_sel;
    wire board_sel;
    wire mdio_sel;
    wire tse_sel;
    wire mapped_sel;
    // DMA 寄存器窗口为 [0x10004000, 0x10004200)。这里直接用逻辑与生成读写使能。
    wire dma_sel = addr >= `DMA_BASE && addr < `DMA_END;
    assign dma_mem_write = mem_write && dma_sel;
    assign dma_mem_read = mem_read && dma_sel;

    // 低 128 KiB 映射到数据 RAM。UART 和定时器则逐一比较各个有效的寄存器地址。
    assign ram_sel = (addr >= DATA_RAM_START_ADDR) && (addr < DATA_RAM_END_ADDR);
    assign uart_sel = (addr == UART_TX_DATA_ADDR) ||
                      (addr == UART_STATUS_ADDR) ||
                      (addr == UART_CTRL_ADDR) ||
                      (addr == UART_TX_LEVEL_ADDR);
    assign timer_sel = (addr == TIMER_COUNTER_ADDR) ||
                       (addr == TIMER_COMPARE_ADDR) ||
                       (addr == TIMER_STATUS_ADDR);
    // 开关地址 0x10002008 位于 [0x10002000, 0x10002010)，所以 board_sel = 1。
    // 下一层 board_gpio_mmio 再比较具体地址，区分 LEDR、LEDG、SW 和 KEY。
    assign board_sel = (addr >= BOARD_BASE_ADDR) && (addr < BOARD_END_ADDR);
    assign mdio_sel = (addr >= MDIO_BASE_ADDR) && (addr < MDIO_END_ADDR);
    assign tse_sel = (addr >= TSE_BASE_ADDR) && (addr < TSE_END_ADDR);
    // 任一模块命中就置位，供末尾的仿真检查识别未映射的写地址。
    assign mapped_sel = ram_sel || uart_sel || timer_sel ||
                        board_sel || mdio_sel || tse_sel || dma_sel;

    // Requests are combinational one-cycle qualifications of the CPU MEM-stage
    // request. Defaults make the no-request/unmapped behavior explicit.
    // 第二步，组合逻辑先把使能全部置 0，再按请求类型选通目标设备。
    // 这样空闲时不会沿用上一次的读写使能，各分支也都有明确的赋值。
    always_comb begin
        ram_mem_write = 1'b0;
        ram_mem_read = 1'b0;
        uart_mem_write = 1'b0;
        uart_mem_read = 1'b0;
        timer_mem_write = 1'b0;
        timer_mem_read = 1'b0;
        board_mem_write = 1'b0;
        board_mem_read = 1'b0;
        mdio_mem_write = 1'b0;
        mdio_mem_read = 1'b0;
        tse_mem_write = 1'b0;
        tse_mem_read = 1'b0;

        if (mem_write) begin
            ram_mem_write = ram_sel;
            uart_mem_write = uart_sel;
            timer_mem_write = timer_sel;
            // 写 LEDR 时，addr = 0x10002000 且 mem_write = 1，GPIO 获得写使能。
            // 若 din = 1，GPIO 在复位释放后的有效时钟上升沿保存该值，只点亮 LEDR[0]。
            board_mem_write = board_sel;
            mdio_mem_write = mdio_sel;
            tse_mem_write = tse_sel;
        end
        if (mem_read) begin
            ram_mem_read = ram_sel;
            uart_mem_read = uart_sel;
            timer_mem_read = timer_sel;
            // 读 SW 时，addr = 0x10002008 且 mem_read = 1，此处将 1 送到 GPIO 的 mem_read 端口。
            // 若只有地址匹配而没有读请求，board_mem_read 保持上面的默认值 0。
            board_mem_read = board_sel;
            mdio_mem_read = mdio_sel;
            tse_mem_read = tse_sel;
        end
    end

    // Address regions are non-overlapping; the priority order is nevertheless
    // explicit so an accidental future overlap has deterministic readback.
    // 第三步，多路选择器（MUX）按地址选择一路读回数据。未映射地址默认读回 0。
    // 这些组合逻辑同时工作，译码、读使能和数据选择并不各占一个时钟周期。
    always_comb begin
        dout = 32'b0;
        if (ram_sel) begin
            dout = ram_dout;
        end else if (uart_sel) begin
            dout = uart_dout;
        end else if (timer_sel) begin
            dout = timer_dout;
        end else if (board_sel) begin
            // 读取 SW 时，GPIO 给 18 位开关值的高位补 14 个 0。
            // 若仅 SW5 和 SW0 打开，board_dout = 0x00000021，CPU 读到 32 + 1 = 33。
            dout = board_dout;
        end else if (mdio_sel) begin
            dout = mdio_dout;
        end else if (tse_sel) begin
            dout = tse_dout;
        end else if (dma_sel) begin
            dout = dma_dout;
        end
    end

// 仅在非板级、非综合的仿真中报告未映射写入。该写入不会选通任何外设。
`ifndef BOARD_DE2115
`ifndef SYNTHESIS
    always @(posedge clk or negedge rst_n) begin
        if (rst_n && mem_write && !mapped_sel) begin
            $display("WARNING: write to unmapped address 0x%08h ignored", addr);
        end
    end
`endif
`endif

endmodule
