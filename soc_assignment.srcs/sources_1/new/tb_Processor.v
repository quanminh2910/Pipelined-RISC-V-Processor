`timescale 1ns / 1ps

// ---------------------------------------------------------------------
// Common clock/reset + Processor instantiation helper macro
// ---------------------------------------------------------------------
`define MAKE_COMMON_BLOCK(TESTNAME) \
  reg  clk; \
  reg  rst; \
  wire halt; \
  wire [31:0] trace_writeback_pc; \
  wire [31:0] trace_writeback_inst; \
  \
  Processor dut ( \
    .clk                 (clk), \
    .rst                 (rst), \
    .halt                (halt), \
    .trace_writeback_pc  (trace_writeback_pc), \
    .trace_writeback_inst(trace_writeback_inst) \
  ); \
  \
  initial begin \
    clk = 1'b0; \
    forever #5 clk = ~clk; \
  end \
  \
  initial begin \
    rst = 1'b1; \
    #40; \
    rst = 1'b0; \
  end

// =====================================================================
// 1) testLui: program = [lui x1,0x12345; nop; ...]
// Cocotb: wait 6 cycles, then expect x1 = 0x12345000.
// =====================================================================
module tb_lui;
  `MAKE_COMMON_BLOCK(tb_lui)

  initial begin
    // Wait until reset deasserted
    @(negedge rst);

    // At this point, cycles_current should be 0
    if (dut.datapath.cycles_current !== 32'd0) begin
      $display("tb_lui WARNING: cycles_current not 0 after reset, got %0d",
               dut.datapath.cycles_current);
    end

    // Wait exactly 6 clock cycles, like cocotb
    repeat (6) @(posedge clk);

    // Now cycles_current should be 6
    if (dut.datapath.cycles_current !== 32'd6) begin
      $display("tb_lui FAILED: cycles_current = %0d, expected 6",
               dut.datapath.cycles_current);
      $fatal;
    end

    // Check register value
    if (dut.datapath.rf.regs[1] !== 32'h1234_5000) begin
      $display("tb_lui FAILED: x1 = 0x%08x, expected 0x12345000 (cycle %0d)",
               dut.datapath.rf.regs[1], dut.datapath.cycles_current);
      $fatal;
    end else begin
      $display("tb_lui PASSED: x1 = 0x%08x at cycle %0d",
               dut.datapath.rf.regs[1], dut.datapath.cycles_current);
    end

    #20;
    $finish;
  end

  initial begin
    $dumpfile("tb_lui.vcd");
    $dumpvars(0, tb_lui);
  end
endmodule