`timescale 1ns / 1ns

// registers are 32 bits in RV32
`define REG_SIZE 31

// inst. are 32 bits in RV32IM
`define INST_SIZE 31

// RV opcodes are 7 bits
`define OPCODE_SIZE 6

`define DIVIDER_STAGES 8

// Don't forget your old codes
//`include "cla.v"
//`include "DividerUnsignedPipelined.v"

module RegFile (
  input      [        4:0] rd,
  input      [`REG_SIZE:0] rd_data,
  input      [        4:0] rs1,
  output reg [`REG_SIZE:0] rs1_data,
  input      [        4:0] rs2,
  output reg [`REG_SIZE:0] rs2_data,
  input                    clk,
  input                    we,
  input                    rst
);
  localparam NumRegs = 32;
  reg [`REG_SIZE:0] regs[0:NumRegs-1];

  integer i;
  always @(posedge clk) begin
    if (rst) begin
      for (i = 0; i < NumRegs; i = i + 1) begin
        regs[i] <= 32'b0;
      end
    end else if (we && rd != 5'b0) begin
      regs[rd] <= rd_data;
    end
  end

  always @(*) begin
    rs1_data = (rs1 == 5'b0) ? 32'b0 : regs[rs1];
    rs2_data = (rs2 == 5'b0) ? 32'b0 : regs[rs2];
  end

endmodule

module DatapathPipelined (
  input                     clk,
  input                     rst,
  output     [ `REG_SIZE:0] pc_to_imem,
  input      [`INST_SIZE:0] inst_from_imem,
  // dmem is read/write
  output reg [ `REG_SIZE:0] addr_to_dmem,
  input      [ `REG_SIZE:0] load_data_from_dmem,
  output reg [ `REG_SIZE:0] store_data_to_dmem,
  output reg [         3:0] store_we_to_dmem,
  output reg                halt,
  // The PC of the inst currently in Writeback. 0 if not a valid inst.
  output reg [ `REG_SIZE:0] trace_writeback_pc,
  // The bits of the inst currently in Writeback. 0 if not a valid inst.
  output reg [`INST_SIZE:0] trace_writeback_inst
);

  // opcodes - see section 19 of RiscV spec
  localparam [`OPCODE_SIZE:0] OpcodeLoad    = 7'b00_000_11;
  localparam [`OPCODE_SIZE:0] OpcodeStore   = 7'b01_000_11;
  localparam [`OPCODE_SIZE:0] OpcodeBranch  = 7'b11_000_11;
  localparam [`OPCODE_SIZE:0] OpcodeJalr    = 7'b11_001_11;
  localparam [`OPCODE_SIZE:0] OpcodeMiscMem = 7'b00_011_11;
  localparam [`OPCODE_SIZE:0] OpcodeJal     = 7'b11_011_11;

  localparam [`OPCODE_SIZE:0] OpcodeRegImm  = 7'b00_100_11;
  localparam [`OPCODE_SIZE:0] OpcodeRegReg  = 7'b01_100_11;
  localparam [`OPCODE_SIZE:0] OpcodeEnviron = 7'b11_100_11;

  localparam [`OPCODE_SIZE:0] OpcodeAuipc   = 7'b00_101_11;
  localparam [`OPCODE_SIZE:0] OpcodeLui     = 7'b01_101_11;

  // cycle counter, not really part of any stage but useful for orienting within GtkWave
  // do not rename this as the testbench uses this value
  reg [`REG_SIZE:0] cycles_current;
  always @(posedge clk) begin
    if (rst) begin
      cycles_current <= 0;
    end else begin
      cycles_current <= cycles_current + 1;
    end
  end

  /***************/
  /* FETCH STAGE */
  /***************/

  reg  [`REG_SIZE:0] f_pc_current;
  reg  [`REG_SIZE:0] f_inst_reg;   // NEW: registered instruction from imem
  wire [`REG_SIZE:0] f_inst;
  wire [`REG_SIZE:0] f_pc_plus_4;
  
  assign f_pc_plus_4 = f_pc_current + 4;

  // PC control - handle branches and jumps
  wire                x_branch_taken;
  wire [`REG_SIZE:0]  x_pc_target;
  wire                stall_f;
  wire                flush_f;

  // program counter
  always @(posedge clk) begin
    if (rst) begin
      f_pc_current <= 32'd0;
    end else if (!stall_f) begin
      if (x_branch_taken) begin
        f_pc_current <= x_pc_target;
      end else begin
        f_pc_current <= f_pc_plus_4;
      end
    end
  end
  
  // send PC to imem
  assign pc_to_imem = f_pc_current;

  // NEW: register instruction from imem so it is aligned with PC
  always @(posedge clk) begin
    if (rst) begin
      f_inst_reg <= 32'b0;
    end else if (!stall_f) begin
      f_inst_reg <= inst_from_imem;
    end
  end

  assign f_inst = f_inst_reg;

  /****************/
  /* DECODE STAGE */
  /****************/

  // F/D pipeline registers
  reg [`REG_SIZE:0]  d_pc;
  reg [`INST_SIZE:0] d_inst;
  reg                d_valid;

  wire               stall_d;
  wire               flush_d;

  always @(posedge clk) begin
    if (rst || flush_d) begin
      d_pc    <= 32'b0;
      d_inst  <= 32'b0;
      d_valid <= 1'b0;
    end else if (!stall_d) begin
      d_pc    <= f_pc_current;
      d_inst  <= f_inst;
      d_valid <= 1'b1;
    end
  end

  // Decode instruction fields
  wire [6:0]  d_opcode;
  wire [4:0]  d_rd;
  wire [2:0]  d_funct3;
  wire [4:0]  d_rs1;
  wire [4:0]  d_rs2;
  wire [6:0]  d_funct7;
  wire [11:0] d_imm_i;
  wire [11:0] d_imm_s;
  wire [12:0] d_imm_b;
  wire [19:0] d_imm_u;
  wire [20:0] d_imm_j;

  assign d_opcode = d_inst[6:0];
  assign d_rd     = d_inst[11:7];
  assign d_funct3 = d_inst[14:12];
  assign d_rs1    = d_inst[19:15];
  assign d_rs2    = d_inst[24:20];
  assign d_funct7 = d_inst[31:25];
  
  // Immediate formats
  assign d_imm_i = d_inst[31:20];
  assign d_imm_s = {d_inst[31:25], d_inst[11:7]};
  assign d_imm_b = {d_inst[31], d_inst[7], d_inst[30:25], d_inst[11:8], 1'b0};
  assign d_imm_u = d_inst[31:12];
  assign d_imm_j = {d_inst[31], d_inst[19:12], d_inst[20], d_inst[30:21], 1'b0};

  // Sign-extended immediates
  wire [`REG_SIZE:0] d_imm_i_sext;
  wire [`REG_SIZE:0] d_imm_s_sext;
  wire [`REG_SIZE:0] d_imm_b_sext;
  wire [`REG_SIZE:0] d_imm_u_ext;
  wire [`REG_SIZE:0] d_imm_j_sext;

  assign d_imm_i_sext = {{20{d_imm_i[11]}}, d_imm_i};
  assign d_imm_s_sext = {{20{d_imm_s[11]}}, d_imm_s};
  assign d_imm_b_sext = {{19{d_imm_b[12]}}, d_imm_b};
  assign d_imm_u_ext  = {d_imm_u, 12'b0};
  assign d_imm_j_sext = {{11{d_imm_j[20]}}, d_imm_j};

  // Register file
  wire [`REG_SIZE:0] d_rs1_data;
  wire [`REG_SIZE:0] d_rs2_data;
  reg                w_reg_we;
  reg  [4:0]         w_rd;
  wire [`REG_SIZE:0] w_rd_data;

  RegFile rf (
    .clk      (clk),
    .rst      (rst),
    .rs1      (d_rs1),
    .rs1_data (d_rs1_data),
    .rs2      (d_rs2),
    .rs2_data (d_rs2_data),
    .rd       (w_rd),
    .rd_data  (w_rd_data),
    .we       (w_reg_we)
  );

  // Control signals
  wire d_reg_we;
  wire d_mem_we;
  wire d_mem_re;
  wire [1:0] d_alu_src_a;
  wire [1:0] d_alu_src_b;
  wire [3:0] d_alu_op;
  wire [1:0] d_wb_sel;
  wire d_is_branch;
  wire d_is_jump;
  wire d_is_jalr;
  wire d_halt;

  // Decode control signals based on opcode
  assign d_reg_we = (d_opcode == OpcodeRegImm || d_opcode == OpcodeRegReg || 
                     d_opcode == OpcodeLoad || d_opcode == OpcodeLui || 
                     d_opcode == OpcodeAuipc || d_opcode == OpcodeJal || 
                     d_opcode == OpcodeJalr) && d_valid;
  
  assign d_mem_we = (d_opcode == OpcodeStore) && d_valid;
  assign d_mem_re = (d_opcode == OpcodeLoad) && d_valid;
  assign d_is_branch = (d_opcode == OpcodeBranch) && d_valid;
  assign d_is_jump = (d_opcode == OpcodeJal) && d_valid;
  assign d_is_jalr = (d_opcode == OpcodeJalr) && d_valid;
  assign d_halt = (d_opcode == OpcodeEnviron && d_funct3 == 3'b0 && d_imm_i == 12'b0) && d_valid;

  /*****************/
  /* EXECUTE STAGE */
  /*****************/

  // D/X pipeline registers
  reg [`REG_SIZE:0]  x_pc;
  reg [`INST_SIZE:0] x_inst;
  reg                x_valid;
  reg [4:0]          x_rd;
  reg [2:0]          x_funct3;
  reg [`REG_SIZE:0]  x_rs1_data;
  reg [`REG_SIZE:0]  x_rs2_data;
  reg [`REG_SIZE:0]  x_imm;
  reg                x_reg_we;
  reg                x_mem_we;
  reg                x_mem_re;
  reg [1:0]          x_alu_src_a;
  reg [1:0]          x_alu_src_b;
  reg [3:0]          x_alu_op;
  reg [1:0]          x_wb_sel;
  reg                x_is_branch;
  reg                x_is_jump;
  reg                x_is_jalr;
  reg                x_halt;
  reg [4:0]          x_rs1;
  reg [4:0]          x_rs2;

  wire               stall_x;
  wire               flush_x;

  // Select correct immediate based on instruction type
  wire [`REG_SIZE:0] d_imm_selected;
  assign d_imm_selected = (d_opcode == OpcodeRegImm) ? d_imm_i_sext :
                          (d_opcode == OpcodeLoad)   ? d_imm_i_sext :
                          (d_opcode == OpcodeStore)  ? d_imm_s_sext :
                          (d_opcode == OpcodeBranch) ? d_imm_b_sext :
                          (d_opcode == OpcodeJal)    ? d_imm_j_sext :
                          (d_opcode == OpcodeJalr)   ? d_imm_i_sext :
                          (d_opcode == OpcodeLui)    ? d_imm_u_ext :
                          (d_opcode == OpcodeAuipc)  ? d_imm_u_ext :
                          32'b0;

  always @(posedge clk) begin
    if (rst || flush_x) begin
      x_pc        <= 32'b0;
      x_inst      <= 32'b0;
      x_valid     <= 1'b0;
      x_rd        <= 5'b0;
      x_funct3    <= 3'b0;
      x_rs1_data  <= 32'b0;
      x_rs2_data  <= 32'b0;
      x_imm       <= 32'b0;
      x_reg_we    <= 1'b0;
      x_mem_we    <= 1'b0;
      x_mem_re    <= 1'b0;
      x_alu_src_a <= 2'b0;
      x_alu_src_b <= 2'b0;
      x_alu_op    <= 4'b0;
      x_wb_sel    <= 2'b0;
      x_is_branch <= 1'b0;
      x_is_jump   <= 1'b0;
      x_is_jalr   <= 1'b0;
      x_halt      <= 1'b0;
      x_rs1       <= 5'b0;
      x_rs2       <= 5'b0;
    end else if (!stall_x) begin
      x_pc        <= d_pc;
      x_inst      <= d_inst;
      x_valid     <= d_valid;
      x_rd        <= d_rd;
      x_funct3    <= d_funct3;
      x_rs1_data  <= d_rs1_data;
      x_rs2_data  <= d_rs2_data;
      x_imm       <= d_imm_selected;
      x_reg_we    <= d_reg_we;
      x_mem_we    <= d_mem_we;
      x_mem_re    <= d_mem_re;
      x_wb_sel    <= (d_opcode == OpcodeLoad) ? 2'b01 : 
                     (d_opcode == OpcodeJal || d_opcode == OpcodeJalr) ? 2'b10 :
                     2'b00; // ALU result
      x_is_branch <= d_is_branch;
      x_is_jump   <= d_is_jump;
      x_is_jalr   <= d_is_jalr;
      x_halt      <= d_halt;
      x_rs1       <= d_rs1;
      x_rs2       <= d_rs2;
    end
  end

  // ALU
  wire [`REG_SIZE:0] x_alu_a;
  wire [`REG_SIZE:0] x_alu_b;
  wire [`REG_SIZE:0] x_alu_result;
  wire [`REG_SIZE:0] x_pc_plus_4;

  assign x_pc_plus_4 = x_pc + 4;

  // Forwarding logic
  wire [`REG_SIZE:0] x_rs1_data_fwd;
  wire [`REG_SIZE:0] x_rs2_data_fwd;
  
  assign x_rs1_data_fwd = (x_rs1 != 5'b0 && x_rs1 == m_rd && m_reg_we) ? m_alu_result :
                          (x_rs1 != 5'b0 && x_rs1 == w_rd && w_reg_we) ? w_rd_data :
                          x_rs1_data;
  
  assign x_rs2_data_fwd = (x_rs2 != 5'b0 && x_rs2 == m_rd && m_reg_we) ? m_alu_result :
                          (x_rs2 != 5'b0 && x_rs2 == w_rd && w_reg_we) ? w_rd_data :
                          x_rs2_data;

  // ALU source selection
  assign x_alu_a = (x_inst[6:0] == OpcodeAuipc) ? x_pc : x_rs1_data_fwd;
  assign x_alu_b = (x_inst[6:0] == OpcodeRegReg) ? x_rs2_data_fwd : x_imm;

  // ALU operations
  wire [6:0] x_opcode;
  wire [6:0] x_funct7;
  assign x_opcode = x_inst[6:0];
  assign x_funct7 = x_inst[31:25];

  wire x_alu_sub;
  assign x_alu_sub = (x_opcode == OpcodeRegReg && x_funct7[5]);

  // CLA instantiation
  wire [`REG_SIZE:0] x_add_result;
  wire [`REG_SIZE:0] x_alu_b_inv;
  assign x_alu_b_inv = x_alu_sub ? ~x_alu_b : x_alu_b;
  
  cla adder (
    .a   (x_alu_a),
    .b   (x_alu_b_inv),
    .cin (x_alu_sub),
    .sum (x_add_result)
  );

  // Division
  wire [`REG_SIZE:0] x_div_quotient;
  wire [`REG_SIZE:0] x_div_remainder;
  
  DividerUnsignedPipelined divider (
    .clk         (clk),
    .rst         (rst),
    .stall       (1'b0),
    .i_dividend  (x_rs1_data_fwd),
    .i_divisor   (x_rs2_data_fwd),
    .o_quotient  (x_div_quotient),
    .o_remainder (x_div_remainder)
  );

  // ALU result selection
  reg [`REG_SIZE:0] x_alu_result_comb;
  always @(*) begin
    case (x_funct3)
      3'b000: begin
        if (x_opcode == OpcodeRegReg && x_funct7 == 7'b0000001) begin
          // MUL
          x_alu_result_comb = x_alu_a * x_alu_b;
        end else begin
          // ADD/SUB/ADDI
          x_alu_result_comb = x_add_result;
        end
      end
      3'b001: x_alu_result_comb = x_alu_a << x_alu_b[4:0]; // SLL/SLLI
      3'b010: x_alu_result_comb = ($signed(x_alu_a) < $signed(x_alu_b)) ? 32'b1 : 32'b0; // SLT/SLTI
      3'b011: x_alu_result_comb = (x_alu_a < x_alu_b) ? 32'b1 : 32'b0; // SLTU/SLTIU
      3'b100: begin
        if (x_opcode == OpcodeRegReg && x_funct7 == 7'b0000001) begin
          // DIV
          x_alu_result_comb = x_div_quotient;
        end else begin
          // XOR/XORI
          x_alu_result_comb = x_alu_a ^ x_alu_b;
        end
      end
      3'b101: begin
        if (x_funct7[5]) begin
          // SRA/SRAI
          x_alu_result_comb = $signed(x_alu_a) >>> x_alu_b[4:0];
        end else begin
          // SRL/SRLI
          x_alu_result_comb = x_alu_a >> x_alu_b[4:0];
        end
      end
      3'b110: begin
        if (x_opcode == OpcodeRegReg && x_funct7 == 7'b0000001) begin
          // REM
          x_alu_result_comb = x_div_remainder;
        end else begin
          // OR/ORI
          x_alu_result_comb = x_alu_a | x_alu_b;
        end
      end
      3'b111: x_alu_result_comb = x_alu_a & x_alu_b; // AND/ANDI
      default: x_alu_result_comb = 32'b0;
    endcase
  end

  assign x_alu_result = (x_opcode == OpcodeLui) ? x_imm : x_alu_result_comb;

  // Branch logic
  wire x_branch_cond;
  reg x_branch_cond_comb;
  
  always @(*) begin
    case (x_funct3)
      3'b000: x_branch_cond_comb = (x_rs1_data_fwd == x_rs2_data_fwd); // BEQ
      3'b001: x_branch_cond_comb = (x_rs1_data_fwd != x_rs2_data_fwd); // BNE
      3'b100: x_branch_cond_comb = ($signed(x_rs1_data_fwd) < $signed(x_rs2_data_fwd)); // BLT
      3'b101: x_branch_cond_comb = ($signed(x_rs1_data_fwd) >= $signed(x_rs2_data_fwd)); // BGE
      3'b110: x_branch_cond_comb = (x_rs1_data_fwd < x_rs2_data_fwd); // BLTU
      3'b111: x_branch_cond_comb = (x_rs1_data_fwd >= x_rs2_data_fwd); // BGEU
      default: x_branch_cond_comb = 1'b0;
    endcase
  end

  assign x_branch_cond = x_branch_cond_comb && x_is_branch;
  assign x_branch_taken = x_branch_cond || x_is_jump || x_is_jalr;
  assign x_pc_target = x_is_jalr ? (x_rs1_data_fwd + x_imm) & ~32'b1 : x_pc + x_imm;

  /****************/
  /* MEMORY STAGE */
  /****************/

  // X/M pipeline registers
  reg [`REG_SIZE:0]  m_pc;
  reg [`INST_SIZE:0] m_inst;
  reg                m_valid;
  reg [4:0]          m_rd;
  reg [2:0]          m_funct3;
  reg [`REG_SIZE:0]  m_alu_result;
  reg [`REG_SIZE:0]  m_rs2_data;
  reg                m_reg_we;
  reg                m_mem_we;
  reg                m_mem_re;
  reg [1:0]          m_wb_sel;
  reg                m_halt;

  wire               stall_m;

  always @(posedge clk) begin
    if (rst) begin
      m_pc         <= 32'b0;
      m_inst       <= 32'b0;
      m_valid      <= 1'b0;
      m_rd         <= 5'b0;
      m_funct3     <= 3'b0;
      m_alu_result <= 32'b0;
      m_rs2_data   <= 32'b0;
      m_reg_we     <= 1'b0;
      m_mem_we     <= 1'b0;
      m_mem_re     <= 1'b0;
      m_wb_sel     <= 2'b0;
      m_halt       <= 1'b0;
    end else if (!stall_m) begin
      m_pc         <= x_pc;
      m_inst       <= x_inst;
      m_valid      <= x_valid;
      m_rd         <= x_rd;
      m_funct3     <= x_funct3;
      m_alu_result <= x_alu_result;
      m_rs2_data   <= x_rs2_data_fwd;
      m_reg_we     <= x_reg_we;
      m_mem_we     <= x_mem_we;
      m_mem_re     <= x_mem_re;
      m_wb_sel     <= x_wb_sel;
      m_halt       <= x_halt;
    end
  end

  // Memory interface
  always @(*) begin
    addr_to_dmem = m_alu_result;
    
    // Store data formatting
    case (m_funct3[1:0])
      2'b00: store_data_to_dmem = {4{m_rs2_data[7:0]}}; // SB
      2'b01: store_data_to_dmem = {2{m_rs2_data[15:0]}}; // SH
      2'b10: store_data_to_dmem = m_rs2_data; // SW
      default: store_data_to_dmem = 32'b0;
    endcase
    
    // Store write enable
    if (m_mem_we) begin
      case (m_funct3[1:0])
        2'b00: begin // SB
          case (m_alu_result[1:0])
            2'b00: store_we_to_dmem = 4'b0001;
            2'b01: store_we_to_dmem = 4'b0010;
            2'b10: store_we_to_dmem = 4'b0100;
            2'b11: store_we_to_dmem = 4'b1000;
          endcase
        end
        2'b01: begin // SH
          case (m_alu_result[1])
            1'b0: store_we_to_dmem = 4'b0011;
            1'b1: store_we_to_dmem = 4'b1100;
          endcase
        end
        2'b10: store_we_to_dmem = 4'b1111; // SW
        default: store_we_to_dmem = 4'b0000;
      endcase
    end else begin
      store_we_to_dmem = 4'b0000;
    end
  end

  /*******************/
  /* WRITEBACK STAGE */
  /*******************/

  // M/W pipeline registers
  reg [`REG_SIZE:0]  w_pc;
  reg [`INST_SIZE:0] w_inst;
  reg                w_valid;
  reg [2:0]          w_funct3;
  reg [`REG_SIZE:0]  w_alu_result;
  reg [`REG_SIZE:0]  w_mem_data;
  reg [1:0]          w_wb_sel;
  reg                w_halt;
  // Note: w_rd and w_reg_we declared earlier as they're used in decode stage

  always @(posedge clk) begin
    if (rst) begin
      w_pc         <= 32'b0;
      w_inst       <= 32'b0;
      w_valid      <= 1'b0;
      w_rd         <= 5'b0;
      w_funct3     <= 3'b0;
      w_alu_result <= 32'b0;
      w_mem_data   <= 32'b0;
      w_reg_we     <= 1'b0;
      w_wb_sel     <= 2'b0;
      w_halt       <= 1'b0;
    end else begin
      w_pc         <= m_pc;
      w_inst       <= m_inst;
      w_valid      <= m_valid;
      w_rd         <= m_rd;
      w_funct3     <= m_funct3;
      w_alu_result <= m_alu_result;
      w_mem_data   <= load_data_from_dmem;
      w_reg_we     <= m_reg_we;
      w_wb_sel     <= m_wb_sel;
      w_halt       <= m_halt;
    end
  end

  // Load data formatting
  wire [`REG_SIZE:0] w_load_data;
  reg [`REG_SIZE:0] w_load_data_comb;
  
  always @(*) begin
    case (w_funct3)
      3'b000: begin // LB
        case (w_alu_result[1:0])
          2'b00: w_load_data_comb = {{24{w_mem_data[7]}}, w_mem_data[7:0]};
          2'b01: w_load_data_comb = {{24{w_mem_data[15]}}, w_mem_data[15:8]};
          2'b10: w_load_data_comb = {{24{w_mem_data[23]}}, w_mem_data[23:16]};
          2'b11: w_load_data_comb = {{24{w_mem_data[31]}}, w_mem_data[31:24]};
        endcase
      end
      3'b001: begin // LH
        case (w_alu_result[1])
          1'b0: w_load_data_comb = {{16{w_mem_data[15]}}, w_mem_data[15:0]};
          1'b1: w_load_data_comb = {{16{w_mem_data[31]}}, w_mem_data[31:16]};
        endcase
      end
      3'b010: w_load_data_comb = w_mem_data; // LW
      3'b100: begin // LBU
        case (w_alu_result[1:0])
          2'b00: w_load_data_comb = {24'b0, w_mem_data[7:0]};
          2'b01: w_load_data_comb = {24'b0, w_mem_data[15:8]};
          2'b10: w_load_data_comb = {24'b0, w_mem_data[23:16]};
          2'b11: w_load_data_comb = {24'b0, w_mem_data[31:24]};
        endcase
      end
      3'b101: begin // LHU
        case (w_alu_result[1])
          1'b0: w_load_data_comb = {16'b0, w_mem_data[15:0]};
          1'b1: w_load_data_comb = {16'b0, w_mem_data[31:16]};
        endcase
      end
      default: w_load_data_comb = 32'b0;
    endcase
  end
  
  assign w_load_data = w_load_data_comb;

  // Writeback data selection
  assign w_rd_data = (w_wb_sel == 2'b01) ? w_load_data :
                     (w_wb_sel == 2'b10) ? w_pc + 4 :
                     w_alu_result;

  // Hazard control
  assign stall_f = 1'b0;
  assign stall_d = 1'b0;
  assign stall_x = 1'b0;
  assign stall_m = 1'b0;
  
  assign flush_f = 1'b0;
  assign flush_d = x_branch_taken;
  assign flush_x = x_branch_taken;

  // Output signals
  always @(*) begin
    halt = w_halt && w_valid;
    trace_writeback_pc   = w_valid ? w_pc   : 32'b0;
    trace_writeback_inst = w_valid ? w_inst : 32'b0;
  end

endmodule

module MemorySingleCycle #(
    parameter NUM_WORDS = 512
) (
    input                    rst,                 // rst for both imem and dmem
    input                    clk,                 // clock for both imem and dmem
	                                              // The memory reads/writes on @(negedge clk)
    input      [`REG_SIZE:0] pc_to_imem,          // must always be aligned to a 4B boundary
    output reg [`REG_SIZE:0] inst_from_imem,      // the value at memory location pc_to_imem
    input      [`REG_SIZE:0] addr_to_dmem,        // must always be aligned to a 4B boundary
    output reg [`REG_SIZE:0] load_data_from_dmem, // the value at memory location addr_to_dmem
    input      [`REG_SIZE:0] store_data_to_dmem,  // the value to be written to addr_to_dmem, controlled by store_we_to_dmem
    // Each bit determines whether to write the corresponding byte of store_data_to_dmem to memory location addr_to_dmem.
    // E.g., 4'b1111 will write 4 bytes. 4'b0001 will write only the least-significant byte.
    input      [        3:0] store_we_to_dmem
);

  // memory is arranged as an array of 4B words
  reg [`REG_SIZE:0] mem_array[0:NUM_WORDS-1];

  // preload instructions to mem_array
  initial begin
    //$readmemh("D:/soc/assignment/mem_initial_contents.hex", mem_array);
    //$readmemh("D:/soc/vs-assign/mem_initial_contents.hex", mem_array);
    $readmemh("D:/soc/assignment/mem_lui.hex", mem_array);
  end

  localparam AddrMsb = $clog2(NUM_WORDS) + 1;
  localparam AddrLsb = 2;

  always @(negedge clk) begin
    inst_from_imem <= mem_array[{pc_to_imem[AddrMsb:AddrLsb]}];
  end

  always @(negedge clk) begin
    if (store_we_to_dmem[0]) begin
      mem_array[addr_to_dmem[AddrMsb:AddrLsb]][7:0] <= store_data_to_dmem[7:0];
    end
    if (store_we_to_dmem[1]) begin
      mem_array[addr_to_dmem[AddrMsb:AddrLsb]][15:8] <= store_data_to_dmem[15:8];
    end
    if (store_we_to_dmem[2]) begin
      mem_array[addr_to_dmem[AddrMsb:AddrLsb]][23:16] <= store_data_to_dmem[23:16];
    end
    if (store_we_to_dmem[3]) begin
      mem_array[addr_to_dmem[AddrMsb:AddrLsb]][31:24] <= store_data_to_dmem[31:24];
    end
    // dmem is "read-first": read returns value before the write
    load_data_from_dmem <= mem_array[{addr_to_dmem[AddrMsb:AddrLsb]}];
  end
endmodule

/* This design has just one clock for both processor and memory. */
module Processor (
    input                 clk,
    input                 rst,
    output                halt,
    output [ `REG_SIZE:0] trace_writeback_pc,
    output [`INST_SIZE:0] trace_writeback_inst
);

  wire [`INST_SIZE:0] inst_from_imem;
  wire [ `REG_SIZE:0] pc_to_imem, mem_data_addr, mem_data_loaded_value, mem_data_to_write;
  wire [         3:0] mem_data_we;

  // This wire is set by cocotb to the name of the currently-running test, to make it easier
  // to see what is going on in the waveforms.
  wire [(8*32)-1:0] test_case;

  MemorySingleCycle #(
      .NUM_WORDS(8192)
  ) memory (
    .rst                 (rst),
    .clk                 (clk),
    // imem is read-only
    .pc_to_imem          (pc_to_imem),
    .inst_from_imem      (inst_from_imem),
    // dmem is read-write
    .addr_to_dmem        (mem_data_addr),
    .load_data_from_dmem (mem_data_loaded_value),
    .store_data_to_dmem  (mem_data_to_write),
    .store_we_to_dmem    (mem_data_we)
  );

  DatapathPipelined datapath (
    .clk                  (clk),
    .rst                  (rst),
    .pc_to_imem           (pc_to_imem),
    .inst_from_imem       (inst_from_imem),
    .addr_to_dmem         (mem_data_addr),
    .store_data_to_dmem   (mem_data_to_write),
    .store_we_to_dmem     (mem_data_we),
    .load_data_from_dmem  (mem_data_loaded_value),
    .halt                 (halt),
    .trace_writeback_pc   (trace_writeback_pc),
    .trace_writeback_inst (trace_writeback_inst)
  );

endmodule
