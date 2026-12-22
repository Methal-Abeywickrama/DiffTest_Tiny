// 5-stage RV32I forwarding, load-use stall, and branch/jump flush unit
module hazard_unit (
    input  logic [4:0] id_rs1,
    input  logic [4:0] id_rs2,
    input  logic [4:0] ex_rs1,
    input  logic [4:0] ex_rs2,
    input  logic [4:0] ex_rd,
    input  logic       ex_is_load,

    input  logic [4:0] mem_rd,
    input  logic       mem_reg_write,
    input  logic [4:0] wb_rd,
    input  logic       wb_reg_write,

    input  logic       ex_pc_redirect,

    output logic [1:0] forward_a,
    output logic [1:0] forward_b,

    output logic       stall_if,
    output logic       stall_id,
    output logic       flush_id,
    output logic       flush_ex
);
    logic load_use_stall;

    // Forwarding mux selects (EX/MEM has priority over MEM/WB)
    always_comb begin
        if (mem_reg_write && (mem_rd != 5'd0) && (mem_rd == ex_rs1)) begin
            forward_a = 2'b10;
        end else if (wb_reg_write && (wb_rd != 5'd0) && (wb_rd == ex_rs1)) begin
            forward_a = 2'b01;
        end else begin
            forward_a = 2'b00;
        end

        if (mem_reg_write && (mem_rd != 5'd0) && (mem_rd == ex_rs2)) begin
            forward_b = 2'b10;
        end else if (wb_reg_write && (wb_rd != 5'd0) && (wb_rd == ex_rs2)) begin
            forward_b = 2'b01;
        end else begin
            forward_b = 2'b00;
        end
    end

    // Load-use stall and control-hazard flush
    assign load_use_stall = ex_is_load && (ex_rd != 5'd0) &&
                            ((ex_rd == id_rs1) || (ex_rd == id_rs2));

    assign stall_if = load_use_stall;
    assign stall_id = load_use_stall;
    assign flush_id = ex_pc_redirect;
    assign flush_ex = load_use_stall || ex_pc_redirect;
endmodule
