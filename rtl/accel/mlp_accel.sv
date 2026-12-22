// Module 13: 4-Lane Parallel INT8 MLP Accelerator (64 -> 16 ReLU -> 10)
// - Wide-word 32-bit BSRAM for w1 (1 BSRAM feeds 4 parallel mac_unit lanes!)
// - Synchronous 1-cycle BSRAM reads with 1-cycle prime during BIAS states
// - AXI4-Stream input (64 x INT8 pixels) and AXI4-Stream output (4-bit digit 0..9)
module mlp_accel (
    input  logic              clk,
    input  logic              rst_n,

    // AXI4-Stream Slave Input (64 INT8 pixels)
    input  logic signed [7:0] s_axis_tdata,
    input  logic              s_axis_tvalid,
    output logic              s_axis_tready,

    // AXI4-Stream Master Output (predicted digit 0..9)
    output logic        [3:0] m_axis_tdata,
    output logic              m_axis_tvalid,
    input  logic              m_axis_tready,

    // Status
    output logic              busy
);
    // -------------------------------------------------------------------------
    // Weight, Bias & Activation Memories (loaded from Module 11 exports)
    // -------------------------------------------------------------------------
    logic        [31:0] w1_rom [0:255]; // 4 groups x 64 words; each word packs {lane3,lane2,lane1,lane0}
    logic signed [31:0] b1_rom [0:15];  // 16 FC1 biases (INT32)
    logic signed [7:0]  w2_rom [0:159]; // 10 classes x 16 weights (INT8)
    logic signed [31:0] b2_rom [0:9];   // 10 FC2 biases (INT32)

    logic signed [7:0]  x_buf  [0:63];  // 64 input pixels
    logic signed [7:0]  h_buf  [0:15];  // 16 hidden activations (FC1 -> FC2)

    initial begin
        $readmemh("nn/weights/w1_packed4.hex", w1_rom);
        $readmemh("nn/weights/b1.hex",         b1_rom);
        $readmemh("nn/weights/w2.hex",         w2_rom);
        $readmemh("nn/weights/b2.hex",         b2_rom);
    end

    // -------------------------------------------------------------------------
    // FSM State & Counters
    // -------------------------------------------------------------------------
    typedef enum logic [2:0] {
        S_LOAD_IMG,
        S_FC1_BIAS,
        S_FC1_MAC,
        S_FC1_STORE,
        S_FC2_BIAS,
        S_FC2_MAC,
        S_FC2_ARGMAX,
        S_OUT_VALID
    } state_t;

    state_t state;

    logic [5:0]  px_cnt;     // 0..63 pixel counter during S_LOAD_IMG
    logic [1:0]  group;      // 0..3 FC1 neuron group (4 neurons per pass)
    logic [5:0]  step;       // 0..63 (FC1) or 0..15 (FC2) MAC step counter
    logic [3:0]  cls_idx;    // 0..9 FC2 output class counter

    logic signed [31:0] best_logit;
    logic        [3:0]  best_cls;

    // -------------------------------------------------------------------------
    // Synchronous BSRAM Read Signals (1-cycle read latency)
    // -------------------------------------------------------------------------
    logic [7:0]        w1_addr;
    logic [31:0]       w1_rdata;

    logic [5:0]        x_addr;
    logic signed [7:0] x_rdata;

    logic [7:0]        w2_addr;
    logic signed [7:0] w2_rdata;

    logic [3:0]        h_addr;
    logic signed [7:0] h_rdata;

    // Synchronous 1-cycle memory reads (infers Gowin BSRAM; no reset on arrays)
    always_ff @(posedge clk) begin : transfer_data
        w1_rdata <= w1_rom[w1_addr];
        x_rdata  <= x_buf[x_addr];
        w2_rdata <= w2_rom[w2_addr];
        h_rdata  <= h_buf[h_addr];
    end


    // -------------------------------------------------------------------------
    // 4 Parallel MAC Lanes (mac_unit[0..3])
    //   - During FC1: all 4 lanes active (broadcast x_rdata, packed w1_rdata,
    //                 b1_rom[{group, lane}], relu_en = 1, shift = 9)
    //   - During FC2: lane 0 active (h_rdata, w2_rdata, b2_rom[cls_idx],
    //                 relu_en = 0, shift = 0)
    // -------------------------------------------------------------------------
    logic               is_fc2;
    logic               mac_load_bias;
    logic               mac_en;
    logic               mac_relu_en;
    logic        [4:0]  mac_shift;
    logic signed [7:0]  mac_a    [0:3];
    logic signed [7:0]  mac_b    [0:3];
    logic signed [31:0] mac_bias [0:3];
    logic signed [31:0] mac_acc  [0:3];
    logic signed [7:0]  mac_q    [0:3];

    // MAC lane control & input muxing (FC1: 4 parallel lanes; FC2: lane 0)
    always_comb begin : MAC_Lane_Control
        is_fc2        = (state == S_FC2_BIAS || state == S_FC2_ARGMAX || state == S_FC2_MAC);
        mac_load_bias = (state == S_FC1_BIAS || state == S_FC2_BIAS);
        mac_en        = (state == S_FC1_MAC  || state == S_FC2_MAC);
        mac_relu_en   = !is_fc2;
        mac_shift     = is_fc2 ? 5'd0 : 5'd9;

        for (int i = 0; i < 4; i++) begin
            case (i)
                0: begin
                    if (is_fc2) begin
                        mac_a[0]    = h_rdata;
                        mac_b[0]    = w2_rdata;
                        mac_bias[0] = b2_rom[cls_idx];
                    end else begin
                        mac_a[0]    = x_rdata;
                        mac_bias[0] = b1_rom[{group, 2'd0}];
                        mac_b[0]    = $signed(w1_rdata[7:0]);
                    end
                end
                default: begin
                    mac_a[i]    = x_rdata;
                    mac_b[i]    = $signed(w1_rdata[i*8 +: 8]);
                    mac_bias[i] = b1_rom[{group, i[1:0]}];
                end
            endcase
        end
    end

    // 4 parallel mac_unit instances (4x MULT9X9 DSP)
    generate
        for (genvar g = 0; g < 4; g++) begin : gen_lane
            mac_unit mac_u (
                .clk       (clk),
                .rst_n     (rst_n),
                .load_bias (mac_load_bias),
                .en        (mac_en),
                .relu_en   (mac_relu_en),
                .shift     (mac_shift),
                .a         (mac_a[g]),
                .b         (mac_b[g]),
                .bias_in   (mac_bias[g]),
                .acc_out   (mac_acc[g]),
                .q_out     (mac_q[g])
            );
        end
    endgenerate

    // Next-address generation (1-cycle BSRAM prime: addr 0 in BIAS, step+1 in MAC)
    always_comb begin : next_address_generation
        w1_addr = 8'd0;
        x_addr  = 6'd0;
        w2_addr = 8'd0;
        h_addr  = 4'd0;
        case (state)
            S_FC1_BIAS: begin
                w1_addr = {group, 6'd0};
                x_addr  = 6'd0;
            end
            S_FC1_MAC: begin
                w1_addr = {group, step + 6'd1};
                x_addr  = step + 6'd1;
            end
            S_FC2_BIAS: begin
                w2_addr = {cls_idx, 4'd0};
                h_addr  = 4'd0;
            end
            S_FC2_MAC: begin
                w2_addr = {cls_idx, step[3:0] + 4'd1};
                h_addr  = step[3:0] + 4'd1;
            end
            default: ;
        endcase
    end

    // AXI4-Stream & status combinational outputs
    always_comb begin : axi_stream_outputs
        s_axis_tready = (state == S_LOAD_IMG);
        m_axis_tvalid = (state == S_OUT_VALID);
        m_axis_tdata  = best_cls;
        busy          = (state != S_LOAD_IMG);
    end


    // Main 8-state control FSM
    always_ff @(posedge clk) begin : Main_control_fsm
        if (!rst_n) begin
            state      <= S_LOAD_IMG;
            px_cnt     <= 6'd0;
            group      <= 2'd0;
            step       <= 6'd0;
            cls_idx    <= 4'd0;
            best_logit <= 32'sd0;
            best_cls   <= 4'd0;
        end else begin
            case (state)
                S_LOAD_IMG: begin
                    if (s_axis_tready && s_axis_tvalid) begin
                        x_buf[px_cnt] <= s_axis_tdata;
                        if (px_cnt == 6'd63) begin
                            group <= 2'd0;
                            step  <= 6'd0;
                            state <= S_FC1_BIAS;
                        end else begin
                            px_cnt <= px_cnt + 6'd1;
                        end
                    end
                end

                S_FC1_BIAS: begin
                    step  <= 6'd0;
                    state <= S_FC1_MAC;
                end

                S_FC1_MAC: begin
                    if (step == 6'd63) begin
                        state <= S_FC1_STORE;
                    end else begin
                        step <= step + 6'd1;
                    end
                end

                S_FC1_STORE: begin
                    h_buf[{group, 2'd0}] <= mac_q[0];
                    h_buf[{group, 2'd1}] <= mac_q[1];
                    h_buf[{group, 2'd2}] <= mac_q[2];
                    h_buf[{group, 2'd3}] <= mac_q[3];
                    if (group == 2'd3) begin
                        cls_idx <= 4'd0;
                        state   <= S_FC2_BIAS;
                    end else begin
                        group <= group + 2'd1;
                        state <= S_FC1_BIAS;
                    end
                end

                S_FC2_BIAS: begin
                    step  <= 6'd0;
                    state <= S_FC2_MAC;
                end

                S_FC2_MAC: begin
                    if (step == 6'd15) begin
                        state <= S_FC2_ARGMAX;
                    end else begin
                        step <= step + 6'd1;
                    end
                end

                S_FC2_ARGMAX: begin
                    if (cls_idx == 4'd0 || mac_acc[0] > best_logit) begin
                        best_logit <= mac_acc[0];
                        best_cls   <= cls_idx;
                    end
                    if (cls_idx == 4'd9) begin
                        state <= S_OUT_VALID;
                    end else begin
                        cls_idx <= cls_idx + 4'd1;
                        state   <= S_FC2_BIAS;
                    end
                end

                S_OUT_VALID: begin
                    if (m_axis_tvalid && m_axis_tready) begin
                        px_cnt <= 6'd0;
                        state  <= S_LOAD_IMG;
                    end
                end

                default: state <= S_LOAD_IMG;
            endcase
        end
    end

    // Formal verification properties (AXI4-Stream stability & valid digit range)
    `ifdef FORMAL
        logic f_past_valid = 1'b0;

        always_comb begin
            if (!f_past_valid) assume(!rst_n);
            if (f_past_valid && m_axis_tvalid) begin
                assert(m_axis_tdata <= 4'd9);
            end
        end

        always_ff @(posedge clk) begin
            f_past_valid <= 1'b1;
            if (f_past_valid && $past(rst_n) && $past(m_axis_tvalid) && !$past(m_axis_tready)) begin
                assert(m_axis_tdata == $past(m_axis_tdata));
                assert(m_axis_tvalid);
            end
        end
    `endif

endmodule
