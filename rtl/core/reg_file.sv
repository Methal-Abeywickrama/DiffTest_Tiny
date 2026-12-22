module reg_file (
    input  logic        clk,
    input  logic        we,
    input  logic [4:0]  rs1,
    input  logic [4:0]  rs2,
    input  logic [4:0]  rd,
    input  logic [31:0] wdata,
    output logic [31:0] rdata1,
    output logic [31:0] rdata2
);
    logic [31:0] regs [31:0];

    always_comb begin : readPorts
        rdata1 = (rs1 == 5'd0) ? 32'd0 : regs[rs1];
        rdata2 = (rs2 == 5'd0) ? 32'd0 : regs[rs2];
    end

    always_ff @(posedge clk) begin : writePort
        if (we == 1 && rd != 5'd0) begin
            regs[rd] <= wdata;
        end
    end
endmodule
