// RV32I SoC top-level for Tang Nano 20K (64-word IMEM/DMEM, MMIO LEDs and UART TX)
module soc_top (
    input  logic       clk,
    output logic       uart_tx,
    output logic [5:0] led
);
    // Power-on reset
    /* verilator lint_off PROCASSINIT */
    logic [3:0] por_cnt = 4'd0;
    /* verilator lint_on PROCASSINIT */
    logic rst_n;
    logic [31:0] cycle_cnt;
    assign rst_n = &por_cnt;
    logic mlp_s_tready, mlp_m_tvalid, mlp_busy;
    logic [3:0] mlp_result;

    always_ff @(posedge clk) begin : incrementPorcent
        if (!rst_n) begin
            por_cnt <= por_cnt + 4'd1;
            cycle_cnt <= 32'd0;
        end else begin
            cycle_cnt <= cycle_cnt + 32'd1;
            
        end


    end

    // Harvard CPU bus
    logic [31:0] imem_addr, imem_rdata, dmem_addr, dmem_wdata, dmem_rdata;
    logic dmem_we;

    pipe_cpu u_cpu (.*);
    mlp_accel u_mlp (
        .clk (clk),
        .rst_n (rst_n),
        .s_axis_tdata  ($signed(dmem_wdata[7:0])),
        .s_axis_tvalid (dmem_we && (dmem_addr == 32'h8000_1000)),
        .s_axis_tready (mlp_s_tready),
        .m_axis_tdata  (mlp_result) ,
        .m_axis_tvalid (mlp_m_tvalid),
        .m_axis_tready (dmem_we && (dmem_addr == 32'h8000_1008)),
        .busy (mlp_busy)
    );

    // Instruction ROM
    logic [31:0] imem [0:511];
    initial $readmemh("soc/program.hex", imem);
    assign imem_rdata = imem[imem_addr[10:2]];

    // UART TX peripheral
    logic [7:0] tx_data;
    logic tx_valid, tx_ready;
    uart_tx u_uart_tx (.*, .tx(uart_tx));

    // Data RAM and MMIO write decoder
    logic [31:0] dmem [0:127];
    logic [5:0]  led_reg;

    always_ff @(posedge clk) begin : initializing_uartTx
        if (!rst_n) begin
            led_reg  <= 6'd0;
            tx_valid <= 1'b0;
            tx_data  <= 8'd0;
        end else begin
            tx_valid <= 1'b0;
            if (dmem_we == 1'b1) begin
                if (dmem_addr[31] == 1'b0) begin
                    dmem[dmem_addr[8:2]] <= dmem_wdata;
                end else if (dmem_addr == 32'h8000_0000) begin
                    led_reg <= dmem_wdata[5:0];
                end else if (dmem_addr == 32'h8000_0004) begin
                    tx_data  <= dmem_wdata[7:0];
                    tx_valid <= 1'b1;
                end else begin
                    tx_valid <= 1'b0;
                end
            end else begin
                tx_valid <= 1'b0;
            end
        end
    end

    assign led = ~led_reg;

    // MMIO read mux
    always_comb begin : MMIO_read_MUX
        if (dmem_addr == 32'h8000_0008) begin
            dmem_rdata = {31'd0, tx_ready};
        end else if (dmem_addr == 32'h8000_0000) begin
            dmem_rdata = {26'd0, led_reg};
        end else if (dmem_addr == 32'h8000_000C) begin
            dmem_rdata = cycle_cnt;
        end else if (dmem_addr == 32'h8000_1004) begin
            dmem_rdata = {29'd0, mlp_busy, mlp_s_tready, mlp_m_tvalid};
        end else if (dmem_addr == 32'h8000_1008) begin
            dmem_rdata = {28'd0, mlp_result};
        end else begin
            dmem_rdata = dmem[dmem_addr[8:2]];
        end
    end

endmodule
