// 5-stage pipelined RV32I core (IF -> ID -> EX -> MEM -> WB)
module pipe_cpu (
    input  logic        clk,
    input  logic        rst_n,

    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,

    output logic [31:0] dmem_addr,
    output logic [31:0] dmem_wdata,
    output logic        dmem_we,
    input  logic [31:0] dmem_rdata
);
    // IF stage
    logic [31:0] if_pc, if_pc_plus_4, next_pc;

    // IF/ID register
    logic [31:0] id_pc, id_pc_plus_4, id_instr;

    // ID stage
    logic [6:0]  id_opcode;
    logic [4:0]  id_rd, id_rs1, id_rs2;
    logic [2:0]  id_funct3;
    logic        id_funct7_5;
    logic [31:0] id_imm;
    logic [31:0] rf_rdata1, rf_rdata2;
    logic [31:0] id_rdata1, id_rdata2;
    logic        id_reg_write, id_alu_src_a, id_alu_src_b, id_mem_write;
    logic [3:0]  id_alu_ctrl;
    logic [1:0]  id_result_src;
    logic        id_branch, id_jump, id_jalr;

    // ID/EX register
    logic [31:0] ex_pc, ex_pc_plus_4, ex_rdata1, ex_rdata2, ex_imm;
    logic [4:0]  ex_rs1, ex_rs2, ex_rd;
    logic [2:0]  ex_funct3;
    logic        ex_reg_write, ex_alu_src_a, ex_alu_src_b, ex_mem_write;
    logic [3:0]  ex_alu_ctrl;
    logic [1:0]  ex_result_src;
    logic        ex_branch, ex_jump, ex_jalr;

    // EX stage
    logic [1:0]  forward_a, forward_b;
    logic        stall_if, stall_id, flush_id, flush_ex;
    logic [31:0] fwd_a_val, fwd_b_val;
    logic [31:0] alu_a, alu_b, ex_alu_result;
    logic        ex_branch_taken, ex_pc_redirect;
    logic [31:0] ex_pc_target;
    logic        ex_is_load;

    // EX/MEM register
    logic [31:0] mem_alu_result, mem_store_data, mem_pc_plus_4, mem_imm;
    logic [4:0]  mem_rd;
    logic        mem_reg_write, mem_mem_write;
    logic [1:0]  mem_result_src;

    // MEM stage
    logic [31:0] mem_fwd_data;

    // MEM/WB register
    logic [31:0] wb_alu_result, wb_dmem_rdata, wb_pc_plus_4, wb_imm;
    logic [4:0]  wb_rd;
    logic        wb_reg_write;
    logic [1:0]  wb_result_src;

    // WB stage
    logic [31:0] wb_wdata;

    // --- Stage 1: IF ---
    assign imem_addr    = if_pc;
    assign if_pc_plus_4 = if_pc + 32'd4;

    always_comb begin : next_pcMux
        if (ex_pc_redirect == 1'b1) begin
            next_pc = ex_pc_target;
        end else begin
            next_pc = if_pc_plus_4;
        end
    end

    always_ff @(posedge clk) begin : PCregister
        if (!rst_n) begin
            if_pc <= 32'd0;
        end else if (!stall_if) begin
            if_pc <= next_pc;
        end
    end

    // --- IF/ID Pipeline Register ---
    always_ff @(posedge clk) begin : IF_IDPipelineRegister
        if (!rst_n || flush_id) begin
            id_pc        <= 32'd0;
            id_pc_plus_4 <= 32'd0;
            id_instr     <= 32'h0000_0013; // NOP (addi x0, x0, 0)
        end else if (!stall_id) begin
            id_pc        <= if_pc;
            id_pc_plus_4 <= if_pc_plus_4;
            id_instr     <= imem_rdata;
        end
    end

    // --- Stage 2: ID ---
    always_comb begin : sliceId_instr
        id_opcode   = id_instr[6:0];
        id_rd       = id_instr[11:7];
        id_funct3   = id_instr[14:12];
        id_rs1      = id_instr[19:15];
        id_rs2      = id_instr[24:20];
        id_funct7_5 = id_instr[30];
    end

    control_unit u_control_unit (
        .opcode     (id_opcode),
        .funct3     (id_funct3),
        .funct7_5   (id_funct7_5),
        .reg_write  (id_reg_write),
        .alu_src_a  (id_alu_src_a),
        .alu_src_b  (id_alu_src_b),
        .alu_ctrl   (id_alu_ctrl),
        .mem_write  (id_mem_write),
        .result_src (id_result_src),
        .branch     (id_branch),
        .jump       (id_jump),
        .jalr       (id_jalr)
    );

    imm_gen u_imm_gen (
        .instr (id_instr),
        .imm   (id_imm)
    );

    reg_file u_reg_file (
        .clk    (clk),
        .we     (wb_reg_write),
        .rs1    (id_rs1),
        .rs2    (id_rs2),
        .rd     (wb_rd),
        .wdata  (wb_wdata),
        .rdata1 (rf_rdata1),
        .rdata2 (rf_rdata2)
    );

    // Same-cycle WB-to-ID register bypass
    always_comb begin : WBtoIDInternalBypass
        if (wb_reg_write && (wb_rd != 5'd0) && (wb_rd == id_rs1)) begin
            id_rdata1 = wb_wdata;
        end else begin
            id_rdata1 = rf_rdata1;
        end
        if (wb_reg_write && (wb_rd != 5'd0) && (wb_rd == id_rs2)) begin
            id_rdata2 = wb_wdata;
        end else begin
            id_rdata2 = rf_rdata2;
        end
    end

    // --- ID/EX Pipeline Register ---
    always_ff @(posedge clk) begin : ID_EXPipelineRegister
        if (!rst_n || flush_ex) begin
            {ex_reg_write, ex_mem_write, ex_branch, ex_jump, ex_jalr,
             ex_alu_src_a, ex_alu_src_b} <= 7'd0;
            {ex_alu_ctrl, ex_result_src} <= 6'd0;
            {ex_rs1, ex_rs2, ex_rd}      <= 15'd0;
            {ex_pc, ex_pc_plus_4, ex_rdata1, ex_rdata2, ex_imm, ex_funct3} <= 163'd0;
        end else begin
            {ex_pc, ex_pc_plus_4, ex_rdata1, ex_rdata2, ex_imm} <=
                {id_pc, id_pc_plus_4, id_rdata1, id_rdata2, id_imm};
            {ex_rs1, ex_rs2, ex_rd, ex_funct3} <=
                {id_rs1, id_rs2, id_rd, id_funct3};
            {ex_reg_write, ex_alu_src_a, ex_alu_src_b, ex_mem_write,
             ex_alu_ctrl, ex_result_src, ex_branch, ex_jump, ex_jalr} <=
                {id_reg_write, id_alu_src_a, id_alu_src_b, id_mem_write,
                 id_alu_ctrl, id_result_src, id_branch, id_jump, id_jalr};
        end
    end

    // --- Stage 3: EX ---
    always_comb begin : setting_ex_is_load
        if (ex_result_src == 2'b01) begin // 2'b01 = DMEM (lw)
            ex_is_load = 1'b1;
        end else begin
            ex_is_load = 1'b0;
        end
    end

    hazard_unit u_hazard_unit (
        .id_rs1         (id_rs1),
        .id_rs2         (id_rs2),
        .ex_rs1         (ex_rs1),
        .ex_rs2         (ex_rs2),
        .ex_rd          (ex_rd),
        .ex_is_load     (ex_is_load),
        .mem_rd         (mem_rd),
        .mem_reg_write  (mem_reg_write),
        .wb_rd          (wb_rd),
        .wb_reg_write   (wb_reg_write),
        .ex_pc_redirect (ex_pc_redirect),
        .forward_a      (forward_a),
        .forward_b      (forward_b),
        .stall_if       (stall_if),
        .stall_id       (stall_id),
        .flush_id       (flush_id),
        .flush_ex       (flush_ex)
    );

    // Forwarding muxes (2'b10 = EX/MEM, 2'b01 = MEM/WB, 2'b00 = ID/EX)
    always_comb begin : forwarding_mux
        if (forward_a == 2'b10) begin
            fwd_a_val = mem_fwd_data;
        end else if (forward_a == 2'b01) begin
            fwd_a_val = wb_wdata;
        end else begin
            fwd_a_val = ex_rdata1;
        end

        if (forward_b == 2'b10) begin
            fwd_b_val = mem_fwd_data;
        end else if (forward_b == 2'b01) begin
            fwd_b_val = wb_wdata;
        end else begin
            fwd_b_val = ex_rdata2;
        end

        alu_a = ex_alu_src_a ? ex_pc  : fwd_a_val;
        alu_b = ex_alu_src_b ? ex_imm : fwd_b_val;
    end

    alu u_alu (
        .a        (alu_a),
        .b        (alu_b),
        .alu_ctrl (ex_alu_ctrl),
        .result   (ex_alu_result),
        /* verilator lint_off PINCONNECTEMPTY */
        .zero     ()
        /* verilator lint_on PINCONNECTEMPTY */
    );

    // Branch comparator & PC redirect
    always_comb begin : branchComparator
        case (ex_funct3)
            3'b000:  ex_branch_taken = (fwd_a_val == fwd_b_val);                 // BEQ
            3'b001:  ex_branch_taken = (fwd_a_val != fwd_b_val);                 // BNE
            3'b100:  ex_branch_taken = ($signed(fwd_a_val) < $signed(fwd_b_val));  // BLT
            3'b101:  ex_branch_taken = ($signed(fwd_a_val) >= $signed(fwd_b_val)); // BGE
            3'b110:  ex_branch_taken = (fwd_a_val < fwd_b_val);                  // BLTU
            3'b111:  ex_branch_taken = (fwd_a_val >= fwd_b_val);                 // BGEU
            default: ex_branch_taken = 1'b0;
        endcase

        if (ex_jump || ex_jalr || (ex_branch && ex_branch_taken)) begin
            ex_pc_redirect = 1'b1;
        end else begin
            ex_pc_redirect = 1'b0;
        end

        if (ex_jalr) begin
            ex_pc_target = {ex_alu_result[31:1], 1'b0}; // JALR: (rs1 + imm) & ~1
        end else begin
            ex_pc_target = ex_pc + ex_imm;              // JAL / Branch: PC + imm
        end
    end

    // --- EX/MEM Pipeline Register ---
    always_ff @(posedge clk) begin : EX_MEM_pipeline_register
        if (!rst_n) begin
            mem_reg_write  <= 1'b0;
            mem_mem_write  <= 1'b0;
            mem_result_src <= 2'b00;
            mem_rd         <= 5'd0;
            mem_alu_result <= 32'd0;
            mem_store_data <= 32'd0;
            mem_pc_plus_4  <= 32'd0;
            mem_imm        <= 32'd0;
        end else begin
            mem_reg_write  <= ex_reg_write;
            mem_mem_write  <= ex_mem_write;
            mem_result_src <= ex_result_src;
            mem_rd         <= ex_rd;
            mem_alu_result <= ex_alu_result;
            mem_store_data <= fwd_b_val;
            mem_pc_plus_4  <= ex_pc_plus_4;
            mem_imm        <= ex_imm;
        end
    end

    // --- Stage 4: MEM ---
    always_comb begin : drive_MEM_ports
        dmem_addr  = mem_alu_result;
        dmem_wdata = mem_store_data;
        dmem_we    = mem_mem_write;

        case (mem_result_src)
            2'b11:   mem_fwd_data = mem_imm;        // LUI
            2'b10:   mem_fwd_data = mem_pc_plus_4;  // JAL / JALR
            default: mem_fwd_data = mem_alu_result; // ALU
        endcase
    end

    // --- MEM/WB Pipeline Register ---
    always_ff @(posedge clk) begin : MEM_WB_pipeline_register
        if (!rst_n) begin
            wb_reg_write  <= 1'b0;
            wb_result_src <= 2'b00;
            wb_alu_result <= 32'd0;
            wb_dmem_rdata <= 32'd0;
            wb_pc_plus_4  <= 32'd0;
            wb_imm        <= 32'd0;
            wb_rd         <= 5'd0;
        end else begin
            wb_reg_write  <= mem_reg_write;
            wb_result_src <= mem_result_src;
            wb_alu_result <= mem_alu_result;
            wb_dmem_rdata <= dmem_rdata;
            wb_pc_plus_4  <= mem_pc_plus_4;
            wb_imm        <= mem_imm;
            wb_rd         <= mem_rd;
        end
    end

    // --- Stage 5: WB ---
    always_comb begin : WB_writeback_mux
        case (wb_result_src)
            2'b00:   wb_wdata = wb_alu_result; // ALU
            2'b01:   wb_wdata = wb_dmem_rdata; // DMEM (lw)
            2'b10:   wb_wdata = wb_pc_plus_4;  // JAL / JALR
            default: wb_wdata = wb_imm;        // LUI
        endcase
    end
endmodule
