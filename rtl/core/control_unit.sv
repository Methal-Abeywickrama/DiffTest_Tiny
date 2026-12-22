// RV32I main control decoder
// result_src: 2'b00 = ALU, 2'b01 = DMEM (lw), 2'b10 = PC+4 (jal/jalr), 2'b11 = imm (lui)
// alu_src_a:  1'b0 = rs1, 1'b1 = PC (auipc)
// alu_src_b:  1'b0 = rs2, 1'b1 = imm
module control_unit (
    input  logic [6:0] opcode,
    input  logic [2:0] funct3,
    input  logic       funct7_5,

    output logic       reg_write,
    output logic       alu_src_a,
    output logic       alu_src_b,
    output logic [3:0] alu_ctrl,
    output logic       mem_write,
    output logic [1:0] result_src,
    output logic       branch,
    output logic       jump,
    output logic       jalr
);
    always_comb begin : ctrl_signal_assignments
        reg_write  = 1'b0;
        alu_src_a  = 1'b0;
        alu_src_b  = 1'b0;
        alu_ctrl   = 4'd0;
        mem_write  = 1'b0;
        result_src = 2'b00;
        jump       = 1'b0;
        branch     = 1'b0;
        jalr       = 1'b0;

        case (opcode)
            7'b0110011: begin // R-type ALU (add, sub, sll, slt, sltu, xor, srl, sra, or, and)
                reg_write = 1'b1;
                alu_ctrl  = {funct7_5, funct3};
            end

            7'b0010011: begin // I-type ALU (addi, slti, sltiu, xori, ori, andi, slli, srli, srai)
                reg_write = 1'b1;
                alu_src_b = 1'b1;
                if (funct3 == 3'b101) begin
                    alu_ctrl = {funct7_5, funct3};
                end else begin
                    alu_ctrl = {1'b0, funct3};
                end
            end

            7'b0000011: begin // Load (lw)
                reg_write  = 1'b1;
                alu_src_b  = 1'b1;
                alu_ctrl   = 4'b0000;
                result_src = 2'b01;
            end

            7'b0100011: begin // Store (sw)
                mem_write = 1'b1;
                alu_src_b = 1'b1;
                alu_ctrl  = 4'b0000;
            end

            7'b1100011: begin // Branch (beq, bne, blt, bge, bltu, bgeu)
                branch = 1'b1;
            end

            7'b0110111: begin // LUI
                result_src = 2'b11;
                alu_ctrl   = 4'b0000;
                reg_write  = 1'b1;
            end

            7'b0010111: begin // AUIPC
                reg_write = 1'b1;
                alu_src_a = 1'b1;
                alu_src_b = 1'b1;
            end

            7'b1101111: begin // JAL
                reg_write  = 1'b1;
                result_src = 2'b10;
                jump       = 1'b1;
            end

            7'b1100111: begin // JALR
                jalr       = 1'b1;
                reg_write  = 1'b1;
                result_src = 2'b10;
                alu_src_b  = 1'b1;
            end

            default: reg_write = 1'b0;
        endcase
    end
endmodule
