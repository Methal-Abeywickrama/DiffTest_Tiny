// Signed INT8 x INT8 -> INT32 Multiply-Accumulate (MAC) unit
// Infers a Gowin MULT18X18 DSP block, with arithmetic right shift, ReLU, and INT8 clamp.
module mac_unit (
    input  logic               clk,
    input  logic               rst_n,

    input  logic               load_bias, // 1: initialize acc <= bias_in (start new neuron)
    input  logic               en,        // 1: accumulate acc <= acc + (a * b)
    input  logic               relu_en,   // 1: apply ReLU (FC1), 0: skip ReLU
    input  logic        [4:0]  shift,     // Arithmetic right-shift amount (e.g. 9 for FC1)

    input  logic signed [7:0]  a,         // Signed INT8 activation
    input  logic signed [7:0]  b,         // Signed INT8 weight
    input  logic signed [31:0] bias_in,   // Signed INT32 bias (scale S_w * S_in)

    output logic signed [31:0] acc_out,   // Raw INT32 accumulator (used directly for FC2 logits)
    output logic signed [7:0]  q_out      // Shifted + ReLU + saturated INT8 (used for FC1 -> FC2)
);
    logic signed [15:0] prod;
    logic signed [31:0] prod_ext;
    logic signed [31:0] acc;
    logic signed [31:0] shifted;
    logic signed [31:0] relu_val;

    // Signed 8x8 -> 16-bit product & 32-bit sign-extension
    always_comb begin : multiplication_extension
        prod = a * b;
        prod_ext = $signed({{16{prod[15]}}, prod});
    end

    // INT32 accumulator
    always_ff @( posedge clk ) begin : INT32_accumulator
        if (!rst_n) begin
            acc <= 32'sd0;
        end else if (load_bias) begin
            acc <= bias_in;
        end else if (en) begin
            acc <= acc + prod_ext;
        end
    end

    // Post-processing: arithmetic right shift -> ReLU -> INT8 saturation clamp
    always_comb begin : post_processing
        acc_out = acc;
        shifted = acc >>> shift;
        if (relu_en && shifted < 32'sd0) begin
            relu_val = 32'sd0;
        end else begin
            relu_val = shifted;
        end

        if (relu_val > 32'sd127) begin
            q_out = 8'sd127;
        end else if (relu_val < -32'sd127) begin
            q_out = -8'sd127;
        end else begin
            q_out = relu_val[7:0];
        end
    end

    `ifdef FORMAL
        logic f_past_valid = 1'b0;
        always_ff @( posedge clk ) begin 
            f_past_valid <= 1'b1;
        end
        always_comb begin : checks
            if (!f_past_valid) assume(!rst_n);
            assert(q_out <= 8'sd127 && q_out >= -8'sd127) ;
            if (relu_en) assert(q_out >= 8'sd0);
        end
        always_ff @( posedge clk ) begin 
            
            if (f_past_valid && $past(!rst_n)) begin
                assert(acc_out == 32'sd0);
            end
            if (f_past_valid && $past(rst_n) && $past(load_bias)) assert(acc_out == $past(bias_in));
            if (f_past_valid && $past(rst_n) && !$past(load_bias) && !$past(en)) assert(acc_out == $past(acc_out));
            if (f_past_valid && $past(rst_n) && !$past(load_bias) && $past(en)) begin
                assert(acc_out == $past(acc_out) + ($signed($past(a)) * $signed($past(b))));
            end 
            cover(f_past_valid && rst_n && !load_bias && en);
            cover(f_past_valid && rst_n && q_out == 8'sd127);
            cover(f_past_valid && rst_n && !relu_en && q_out == -8'sd127);
            cover(f_past_valid && rst_n && relu_en && (shifted < 32'sd0) && (q_out == 8'sd0));
        end

    `endif 
endmodule
