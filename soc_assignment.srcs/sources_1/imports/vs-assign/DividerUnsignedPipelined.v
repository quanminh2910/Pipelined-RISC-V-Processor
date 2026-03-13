`timescale 1ns / 1ns

// quotient = dividend / divisor
// Fully-pipelined 8-stage divider.
// Latency: 8 cycles from input to result.
// Throughput: can accept a new (dividend, divisor) every cycle.
// 'stall' is provided but currently ignored (spec says we may ignore it).

module DividerUnsignedPipelined (
    input             clk,
    input             rst,
    input             stall,       // not used yet
    input      [31:0] i_dividend,
    input      [31:0] i_divisor,
    output reg [31:0] o_remainder,
    output reg [31:0] o_quotient
);
  // --------------------------------------------------------------------------
  // Pipeline registers for each of the 8 stages
  // --------------------------------------------------------------------------
  reg [31:0] dividend_reg [0:7];
  reg [31:0] remainder_reg[0:7];
  reg [31:0] quotient_reg [0:7];
  reg [31:0] divisor_reg  [0:7];

  // "inputs" to each stage (what the 4-iteration combinational block sees)
  wire [31:0] stage_dividend_in [0:7];
  wire [31:0] stage_remainder_in[0:7];
  wire [31:0] stage_quotient_in [0:7];
  wire [31:0] stage_divisor_in  [0:7];

  // "outputs" from each stage (after 4 iterations of divu_1iter)
  wire [31:0] stage_dividend_out[0:7];
  wire [31:0] stage_remainder_out[0:7];
  wire [31:0] stage_quotient_out [0:7];

  // Stage 0 takes fresh inputs directly
  assign stage_dividend_in[0] = i_dividend;
  assign stage_remainder_in[0] = 32'b0;
  assign stage_quotient_in[0] = 32'b0;
  assign stage_divisor_in[0]   = i_divisor;

  // Stages 1..7 take the registered result of the previous stage
  genvar gi;
  generate
    for (gi = 1; gi < 8; gi = gi + 1) begin : STAGE_IN_ASSIGN
      assign stage_dividend_in[gi] = dividend_reg[gi-1];
      assign stage_remainder_in[gi] = remainder_reg[gi-1];
      assign stage_quotient_in[gi] = quotient_reg[gi-1];
      assign stage_divisor_in[gi]   = divisor_reg[gi-1];
    end
  endgenerate

  // --------------------------------------------------------------------------
  // 8 pipeline stages, each made of 4 "1-iteration" blocks
  // --------------------------------------------------------------------------
  genvar s;
  generate
    for (s = 0; s < 8; s = s + 1) begin : STAGE
      wire [31:0] d[0:4];
      wire [31:0] r[0:4];
      wire [31:0] q[0:4];

      assign d[0] = stage_dividend_in[s];
      assign r[0] = stage_remainder_in[s];
      assign q[0] = stage_quotient_in[s];

      // 4 iterations of the restoring division algorithm
      divu_1iter iter0 (
        .i_dividend (d[0]),
        .i_divisor  (stage_divisor_in[s]),
        .i_remainder(r[0]),
        .i_quotient (q[0]),
        .o_dividend (d[1]),
        .o_remainder(r[1]),
        .o_quotient (q[1])
      );

      divu_1iter iter1 (
        .i_dividend (d[1]),
        .i_divisor  (stage_divisor_in[s]),
        .i_remainder(r[1]),
        .i_quotient (q[1]),
        .o_dividend (d[2]),
        .o_remainder(r[2]),
        .o_quotient (q[2])
      );

      divu_1iter iter2 (
        .i_dividend (d[2]),
        .i_divisor  (stage_divisor_in[s]),
        .i_remainder(r[2]),
        .i_quotient (q[2]),
        .o_dividend (d[3]),
        .o_remainder(r[3]),
        .o_quotient (q[3])
      );

      divu_1iter iter3 (
        .i_dividend (d[3]),
        .i_divisor  (stage_divisor_in[s]),
        .i_remainder(r[3]),
        .i_quotient (q[3]),
        .o_dividend (d[4]),
        .o_remainder(r[4]),
        .o_quotient (q[4])
      );

      assign stage_dividend_out[s] = d[4];
      assign stage_remainder_out[s] = r[4];
      assign stage_quotient_out[s] = q[4];
    end
  endgenerate

  // --------------------------------------------------------------------------
  // Register the outputs of each stage
  // --------------------------------------------------------------------------
  integer k;
  always @(posedge clk) begin
    if (rst) begin
      for (k = 0; k < 8; k = k + 1) begin
        dividend_reg[k] <= 32'b0;
        remainder_reg[k] <= 32'b0;
        quotient_reg[k]  <= 32'b0;
        divisor_reg[k]   <= 32'b0;
      end
      o_quotient  <= 32'b0;
      o_remainder <= 32'b0;
    end else if (!stall) begin
      for (k = 0; k < 8; k = k + 1) begin
        dividend_reg[k] <= stage_dividend_out[k];
        remainder_reg[k] <= stage_remainder_out[k];
        quotient_reg[k]  <= stage_quotient_out[k];
        divisor_reg[k]   <= stage_divisor_in[k]; // divisor is the same per op
      end

      // Output of the last stage
      o_quotient  <= stage_quotient_out[7];
      o_remainder <= stage_remainder_out[7];
    end
  end

endmodule


// --------------------------------------------------------------------------
// One combinational iteration of unsigned restoring division
// --------------------------------------------------------------------------
module divu_1iter (
    input      [31:0] i_dividend,
    input      [31:0] i_divisor,
    input      [31:0] i_remainder,
    input      [31:0] i_quotient,
    output     [31:0] o_dividend,
    output     [31:0] o_remainder,
    output     [31:0] o_quotient
);
  // Shift left remainder and bring down the MSB of dividend
  wire [31:0] rem_shift = { i_remainder[30:0], i_dividend[31] };

  // Shift dividend left by 1 (we consumed the top bit)
  wire [31:0] div_shift = { i_dividend[30:0], 1'b0 };

  // Two possible next quotient values: append 0 or 1
  wire [31:0] quo_shift_0 = { i_quotient[30:0], 1'b0 };
  wire [31:0] quo_shift_1 = { i_quotient[30:0], 1'b1 };

  // Compare remainder with divisor
  wire        rem_lt_div   = (rem_shift < i_divisor);
  wire [31:0] rem_sub      = rem_shift - i_divisor;

  assign o_dividend = div_shift;
  assign o_remainder = rem_lt_div ? rem_shift : rem_sub;
  assign o_quotient  = rem_lt_div ? quo_shift_0 : quo_shift_1;

endmodule
