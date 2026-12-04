// ARM Single-Cycle CPU
// top-level CPU
module cpu(
  input logic clk,
  input logic reset
);

  // ========== Internal Signal Declarations ==========

  // PC
  logic [63:0] pc_current, pc_next;
  logic [63:0] pc_4;
  logic [63:0] cond_ext_19, br_ext_26;
  logic [63:0] selected_imm, ext_shifted, pc_adder;

  // Instruction Memory
  logic [31:0] instruction;

  // Register File
  logic reg2_loc, reg_write;
  logic [4:0] reg2_mux;
  logic [4:0] read_reg1;
  logic [4:0] write_reg;
  logic [63:0] reg_rd1, reg_rd2, reg_wd;
  logic [63:0] wb_data;
  logic reg_branch;
  logic link;

  // ALU
  logic [1:0] imm_sel;
  logic [63:0] ext_imm;
  logic alu_src;
  logic [2:0] alu_op;
  logic [63:0] alu_mux, alu_result;
  logic alu_zero, alu_negative, alu_overflow, alu_carry;

  // Data Memory
  logic mem_write;
  logic mem_read;
  logic [63:0] mem_read_data;
  logic [63:0] mem_address;
  logic mem_to_reg;

  // Branch
  logic uncond_br, br_taken;
  logic branch_pending;
  logic [63:0] branch_target;

  // Control Signals
  logic zero;
  logic negative, overflow;
  logic flags_write;
  logic negative_flag, overflow_flag;


  // ========== Module Instantiations ==========

  // PC
  pc pc_1(
    .clk(clk),
    .reset(reset),
    .d(pc_next),
    .q(pc_current)
  );

  // Instruction Memory
  instructmem ins_1(
    .address(pc_current),
    .instruction(instruction),
    .clk(clk)
  );

  // Reg2Loc MUX: select between Rm and Rd
  genvar k;
  generate
    for (k = 0; k < 5; k = k + 1) begin : gen_mux2
      mux2 m2_2 (
        .out_2(reg2_mux[k]),
        .a(instruction[k + 16]), // a: Rm
        .b(instruction[k]),      // b: Rd
        .s(reg2_loc)
      );
    end
  endgenerate

  // Register File
  regfile regfile_1 (
    .ReadRegister1(read_reg1),
    .ReadRegister2(reg2_mux),
    .WriteRegister(write_reg),
    .WriteData(reg_wd),
    .clk(clk),
    .RegWrite(reg_write),
    .ReadData1(reg_rd1),
    .ReadData2(reg_rd2)
  );

  // BR reads its target register from instruction[4:0].
  // Other instructions read Rn from instruction[9:5].
  genvar r;
  generate
    for (r = 0; r < 5; r = r + 1) begin : gen_read_reg1
      mux2 read_reg_mux (
        .out_2(read_reg1[r]),
        .a(instruction[r + 5]),
        .b(instruction[r]),
        .s(reg_branch)
      );
    end
  endgenerate

  // BL writes the return address into X30 instead of instruction[4:0].
  genvar w;
  generate
    for (w = 0; w < 5; w = w + 1) begin : gen_write_reg
      mux2 write_reg_mux (
        .out_2(write_reg[w]),
        .a(instruction[w]),
        .b((w == 0) ? 1'b0 : 1'b1),  // X30 = 5'b11110
        .s(link)
      );
    end
  endgenerate

  // ALU
  // Sign extend
  imm_extender imm_gen (
    .instruction(instruction),
    .imm_sel(imm_sel),
    .ext_imm(ext_imm)
  );

  // 2:1 mux for Read data2 and sign extend
  mux2_64 reg_mux (
    .a(reg_rd2),
    .b(ext_imm),
    .sel(alu_src),
    .y(alu_mux)
  );

  // ALU adder
  alu alu_1 (
    .A(reg_rd1),
    .B(alu_mux),
    .cntrl(alu_op),
    .result(alu_result),
    .negative(alu_negative),
    .zero(alu_zero),
    .overflow(alu_overflow),
    .carry_out(alu_carry)
  );

  // Data Memory
  datamem dmem (
    .address(mem_address),       // Changed from alu_result
    .write_enable(mem_write),
    .read_enable(mem_read),
    .write_data(reg_rd2),
    .clk(clk),
    .xfer_size(4'd8),
    .read_data(mem_read_data)
  );

  // Write back 2:1 mux for ALU adder and data memory
  mux2_64 wb_mux (
    .a(alu_result),
    .b(mem_read_data),
    .sel(mem_to_reg),
    .y(wb_data)
  );

  // 2:1 mux for CondAddr19 and BrAddr26 sign extend
  mux2_64 mux_se (
    .a(cond_ext_19),
    .b(br_ext_26),
    .sel(uncond_br),
    .y(selected_imm)
  );

  // Mux for PC+4 and branch target
  mux2_64 mux_final (
    .a(pc_4),
    .b(branch_target),
    .sel(branch_pending),
    .y(pc_next)
  );

  // BL writes PC+4 into X30.
  mux2_64 link_mux (
    .a(wb_data),
    .b(pc_4),
    .sel(link),
    .y(reg_wd)
  );

  // Control Unit
  cpu_control control_1 (
    .instruction(instruction),
    .zero(zero),

    .reg2_loc(reg2_loc),
    .reg_write(reg_write),
    .imm_sel(imm_sel),
    .alu_src(alu_src),
    .alu_op(alu_op),
    .mem_write(mem_write),
    .mem_read(mem_read),
    .mem_to_reg(mem_to_reg),
    .uncond_br(uncond_br),
    .br_taken(br_taken),

    // New Lab 4 connections
    .negative(negative),
    .overflow(overflow),
    .flags_write(flags_write),
    .link(link),
    .reg_branch(reg_branch)
  );


  // ========== Combinational Logic ==========

  // PC+4
  assign pc_4 = pc_current + 64'd4;

  // Sign extension for CondAddr19 and BrAddr26
  genvar i;
  generate
    // CondAddr19 extend from bit 23
    for (i = 0; i < 19; i = i + 1) begin : cond_19
      assign cond_ext_19[i] = instruction[i + 5];
    end

    for (i = 19; i < 64; i = i + 1) begin : cond19_ext
      assign cond_ext_19[i] = instruction[23];
    end

    // BrAddr26 extend from bit 25
    for (i = 0; i < 26; i = i + 1) begin : br_26
      assign br_ext_26[i] = instruction[i];
    end

    for (i = 26; i < 64; i = i + 1) begin : br26_ext
      assign br_ext_26[i] = instruction[25];
    end
  endgenerate

  // Shift by 2 <<2
  assign ext_shifted = {selected_imm[61:0], 2'b00};

  // Adder for PC and <<2
  assign pc_adder = pc_current + ext_shifted;

  // Calculate memory address independently of the gate-level ALU.
  // This avoids the long ripple-carry propagation delay for negative offsets.
  assign mem_address = reg_rd1 + ext_imm;

  // CBZ checks whether Reg[Rd] == 0
  assign zero = (reg_rd2 == 64'b0);

  // Connect stored flags to control unit
  assign negative = negative_flag;
  assign overflow = overflow_flag;


  // ========== Sequential Logic ==========

  // Save the branch destination and execute one delay-slot instruction.
  always_ff @(posedge clk) begin
    if (reset) begin
      branch_pending <= 1'b0;
      branch_target <= 64'b0;
    end
    else begin
      branch_pending <= br_taken;

      if (br_taken) begin
        if (reg_branch)
          branch_target <= reg_rd1;   // BR target
        else
          branch_target <= pc_adder;  // B, BL, B.LT target
      end
    end
  end

  // Store condition flags generated by ALU
  always_ff @(posedge clk) begin
    if (reset) begin
      negative_flag <= 1'b0;
      overflow_flag <= 1'b0;
    end
    else if (flags_write) begin
      negative_flag <= alu_negative;
      overflow_flag <= alu_overflow;
    end
  end

endmodule
