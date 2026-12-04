// ARM Pipelined CPU
// top-level CPU
module cpu (
    input logic clk,
    input logic reset
);

    // ========== signal declarations ==========

    // IF
    logic [63:0] pc_current, pc_next, pc_4;
    logic [31:0] instruction_if;
    logic stall;

    // IF/ID
    logic [63:0] pc_id;
    logic [31:0] instruction_id;

    // ID
    logic reg2_loc, reg_branch;
    logic [4:0] reg2_mux, read_reg1;
    logic [63:0] reg_rd1, reg_rd2;
    logic [63:0] reg_rd1_id, reg_rd2_id;
    logic [63:0] read_data2_id;
    logic [63:0] store_data_id, cbz_data_id;

    logic reg_write_id;
    logic [1:0] imm_sel;
    logic [63:0] ext_imm_id;
    logic alu_src_id;
    logic [2:0] alu_op_id;
    logic mem_write_id, mem_read_id, mem_to_reg_id;
    logic flags_write_id;
    logic uncond_br, br_taken, link;
    logic branch_taken_id;
    logic [63:0] branch_target_id, branch_imm_id, branch_reg_id;
    logic zero_id;
    logic negative_flag, overflow_flag;
    logic branch_negative, branch_overflow;

    logic is_cbz_id;
    logic [4:0] hazard_rs1_id, hazard_rs2_id;
    logic uses_rs1_id, uses_rs2_id;

    // ID/EX
    logic [63:0] pc_ex;
    logic [63:0] read_data1_ex, read_data2_ex, immediate_ex;
    logic [4:0] rs1_ex, rs2_ex, rd_ex;

    logic reg_write_ex, mem_read_ex, mem_write_ex;
    logic mem_to_reg_ex, alu_src_ex;
    logic [2:0] alu_op_ex;
    logic flags_write_ex;
    logic link_ex, reg_branch_ex;

    // Forwarding
    logic [1:0] forward_a, forward_b;
    logic [1:0] forward_store, forward_cbz;

    logic [63:0] forward_data_a, forward_data_b;
    logic [63:0] alu_input_a, alu_input_b;
    logic [63:0] store_data_ex;

    // EX
    logic [63:0] alu_result_ex;
    logic alu_negative, alu_zero;
    logic alu_overflow, alu_carry;
    logic [63:0] mem_address_ex;

    // EX/MEM
    logic [63:0] alu_result_mem;
    logic [63:0] mem_address_mem;
    logic [63:0] write_data_mem;
    logic [4:0] rd_mem;

    logic reg_write_mem, mem_read_mem;
    logic mem_write_mem, mem_to_reg_mem;
    logic link_mem;
    logic [63:0] link_value_mem;

    // MEM
    logic [63:0] mem_read_data;

    // MEM/WB
    logic [63:0] alu_result_wb, mem_data_wb;
    logic [4:0] rd_wb;
    logic reg_write_wb, mem_to_reg_wb;
    logic link_wb;
    logic [63:0] link_value_wb, wb_data_base;

    // WB
    logic [63:0] wb_data;


    // ========== instruction fetch ==========

    pc pc_1 (
        .clk(clk),
        .reset(reset),
        .d(pc_next),
        .q(pc_current)
    );

    instructmem ins_1 (
        .address(pc_current),
        .instruction(instruction_if),
        .clk(clk)
    );

    assign pc_4 = pc_current + 64'd4;

    // Hold PC during a load-use stall
    assign pc_next = stall ? pc_current :
                     (branch_taken_id ? branch_target_id : pc_4);


    // ========== if/id pipeline register ==========

    if_id if_id_1 (
        .clk(clk),
        .reset(reset),
        .enable(!stall),
        .flush(1'b0),
        .pc_in(pc_current),
        .instruction_in(instruction_if),
        .pc_out(pc_id),
        .instruction_out(instruction_id)
    );


    // ========== instruction decode ==========

    genvar k;

    generate
        for (k = 0; k < 5; k = k + 1) begin : gen_reg2_mux
            mux2 reg2_mux_inst (
                .out_2(reg2_mux[k]),
                .a(instruction_id[k+16]),
                .b(instruction_id[k]),
                .s(reg2_loc)
            );
        end
    endgenerate

    generate
        for (k = 0; k < 5; k = k + 1) begin : gen_read_reg1
            mux2 read_reg_mux (
                .out_2(read_reg1[k]),
                .a(instruction_id[k+5]),
                .b(instruction_id[k]),
                // CBZ and BR encode their source register in instruction[4:0].
                .s(reg_branch || is_cbz_id)
            );
        end
    endgenerate


    // ========== register file ==========

    regfile regfile_1 (
        .ReadRegister1(read_reg1),
        .ReadRegister2(reg2_mux),
        .WriteRegister(rd_wb),
        .WriteData(wb_data),
        .clk(clk),
        .RegWrite(reg_write_wb),
        .ReadData1(reg_rd1),
        .ReadData2(reg_rd2)
    );

    // Write-through from WB to ID. The register-file implementation updates
    // its storage on the same rising edge that advances ID/EX, so an
    // instruction decoding a just-written register could otherwise capture
    // the old (possibly unknown) value.
    always_comb begin
        reg_rd1_id = reg_rd1;
        reg_rd2_id = reg_rd2;

        if (reg_write_wb && (rd_wb != 5'd31) && (rd_wb == read_reg1))
            reg_rd1_id = wb_data;

        if (reg_write_wb && (rd_wb != 5'd31) && (rd_wb == reg2_mux))
            reg_rd2_id = wb_data;
    end


    // ========== immediate extension ==========

    imm_extender imm_gen (
        .instruction(instruction_id),
        .imm_sel(imm_sel),
        .ext_imm(ext_imm_id)
    );


    // ========== forwarding unit ==========

    // CBZ uses instruction[4:0] as its source register.
    // STUR also uses instruction[4:0] as its store-data register.
    assign is_cbz_id = (instruction_id[31:24] == 8'b10110100);

    // Only compare source fields that are actual register operands. This
    // avoids false load-use stalls when immediate bits resemble a register ID.
    always_comb begin
        uses_rs1_id = 1'b0;
        uses_rs2_id = 1'b0;

        if ((instruction_id[31:22] == 10'b1001000100) ||
            (instruction_id[31:21] == 11'b10101011000) ||
            (instruction_id[31:21] == 11'b11101011000) ||
            (instruction_id[31:21] == 11'b11111000010) ||
            (instruction_id[31:21] == 11'b11111000000) ||
            (instruction_id[31:21] == 11'b11010110000))
            uses_rs1_id = 1'b1;
        if (is_cbz_id)
            uses_rs1_id = 1'b0;

        if ((instruction_id[31:21] == 11'b10101011000) ||
            (instruction_id[31:21] == 11'b11101011000) ||
            (instruction_id[31:21] == 11'b11111000000) || is_cbz_id)
            uses_rs2_id = 1'b1;

        hazard_rs1_id = uses_rs1_id ? read_reg1 : 5'd31;
        hazard_rs2_id = uses_rs2_id ? reg2_mux : 5'd31;
        branch_negative = flags_write_ex ? alu_negative : negative_flag;
        branch_overflow = flags_write_ex ? alu_overflow : overflow_flag;
    end

    forwarding_unit forwarding_unit_1 (
        // EX-stage ALU sources
        .id_rn(rs1_ex),
        .id_rm(rs2_ex),

        // ID-stage STUR / CBZ source
        .id_rd(instruction_id[4:0]),

        // Producer destination registers
        .ex_mem_rd(rd_mem),
        .mem_wb_rd(rd_wb),

        // Do not forward EX/MEM load addresses as loaded data
        .ex_mem_reg_write(reg_write_mem && !mem_read_mem),
        .mem_wb_reg_write(reg_write_wb),

        .forward_a(forward_a),
        .forward_b(forward_b),
        .forward_store(forward_store),
        .forward_cbz(forward_cbz)
    );


    // ========== id-stage forwarding: stur ==========

    always_comb begin
        if (reg_write_ex && !mem_read_ex && (rd_ex != 5'd31) &&
            (rd_ex == instruction_id[4:0]))
            store_data_id = alu_result_ex;
        else if (reg_write_mem && mem_read_mem && (rd_mem != 5'd31) &&
                 (rd_mem == instruction_id[4:0]))
            store_data_id = mem_read_data;
        else begin
            case (forward_store)
                2'b00: store_data_id = reg_rd2_id;
                2'b01: store_data_id = alu_result_mem;
                2'b10: store_data_id = wb_data;
                default: store_data_id = reg_rd2_id;
            endcase
        end
    end


    // Only replace the second register-file operand for STUR.
    assign read_data2_id = mem_write_id ? store_data_id : reg_rd2_id;


    // ========== id-stage forwarding: cbz ==========

    always_comb begin
        if (reg_write_ex && !mem_read_ex && (rd_ex != 5'd31) &&
            (rd_ex == instruction_id[4:0]))
            cbz_data_id = alu_result_ex;
        else if (reg_write_mem && mem_read_mem && (rd_mem != 5'd31) &&
                 (rd_mem == instruction_id[4:0]))
            cbz_data_id = mem_read_data;
        else begin
            case (forward_cbz)
                2'b00: cbz_data_id = reg_rd2_id;
                2'b01: cbz_data_id = alu_result_mem;
                2'b10: cbz_data_id = wb_data;
                default: cbz_data_id = reg_rd2_id;
            endcase
        end
    end

    // CBZ checks whether its source register is zero.
    assign zero_id = (is_cbz_id)
                   ? (cbz_data_id == 64'b0)
                   : (reg_rd2_id == 64'b0);

    // Branches are resolved in ID. IF/ID continues advancing so that the
    // sequential instruction after the branch executes as its delay slot.
    always_comb begin
        if (uncond_br)
            branch_imm_id = {{36{instruction_id[25]}}, instruction_id[25:0], 2'b00};
        else
            branch_imm_id = {{43{instruction_id[23]}}, instruction_id[23:5], 2'b00};

        branch_reg_id = reg_rd1_id;
        if (reg_branch && reg_write_ex && !mem_read_ex &&
            (rd_ex != 5'd31) && (rd_ex == read_reg1))
            branch_reg_id = alu_result_ex;
        else if (reg_branch && reg_write_mem && !mem_read_mem &&
                 (rd_mem != 5'd31) && (rd_mem == read_reg1))
            branch_reg_id = alu_result_mem;
        else if (reg_branch && reg_write_mem && mem_read_mem &&
                 (rd_mem != 5'd31) && (rd_mem == read_reg1))
            branch_reg_id = mem_read_data;
        else if (reg_branch && reg_write_wb && (rd_wb != 5'd31) &&
                 (rd_wb == read_reg1))
            branch_reg_id = wb_data;

        branch_target_id = reg_branch ? branch_reg_id : (pc_id + branch_imm_id);
        branch_taken_id = br_taken && !stall;
    end


    // ========== control unit ==========

    control control_1 (
        .instruction(instruction_id),
        .zero(zero_id),
        .negative(branch_negative),
        .overflow(branch_overflow),

        .reg2_loc(reg2_loc),
        .reg_write(reg_write_id),
        .imm_sel(imm_sel),
        .alu_src(alu_src_id),
        .alu_op(alu_op_id),
        .mem_write(mem_write_id),
        .mem_read(mem_read_id),
        .mem_to_reg(mem_to_reg_id),
        .uncond_br(uncond_br),
        .br_taken(br_taken),

        .flags_write(flags_write_id),
        .link(link),
        .reg_branch(reg_branch)
    );


    // ========== hazard detection ==========

    hazard_detection_unit hazard_unit (
        .mem_read_ex(mem_read_ex),
        .rd_ex(rd_ex),
        .rs1_id(hazard_rs1_id),
        .rs2_id(hazard_rs2_id),
        .stall(stall)
    );


    // ========== id/ex pipeline register ==========

    id_ex id_ex_1 (
        .clk(clk),
        .reset(reset),
        .flush(stall),

        .pc_in(pc_id),
        .read_data1_in(reg_rd1_id),
        .read_data2_in(read_data2_id),
        .immediate_in(ext_imm_id),

        .rs1_in(read_reg1),
        .rs2_in(reg2_mux),
        .rd_in(link ? 5'd30 : instruction_id[4:0]),

        .reg_write_in(reg_write_id),
        .mem_read_in(mem_read_id),
        .mem_write_in(mem_write_id),
        .mem_to_reg_in(mem_to_reg_id),
        .alu_src_in(alu_src_id),
        .alu_op_in(alu_op_id),
        .flags_write_in(flags_write_id),
        .link_in(link),
        .reg_branch_in(reg_branch),

        .pc_out(pc_ex),
        .read_data1_out(read_data1_ex),
        .read_data2_out(read_data2_ex),
        .immediate_out(immediate_ex),

        .rs1_out(rs1_ex),
        .rs2_out(rs2_ex),
        .rd_out(rd_ex),

        .reg_write_out(reg_write_ex),
        .mem_read_out(mem_read_ex),
        .mem_write_out(mem_write_ex),
        .mem_to_reg_out(mem_to_reg_ex),
        .alu_src_out(alu_src_ex),
        .alu_op_out(alu_op_ex),
        .flags_write_out(flags_write_ex),
        .link_out(link_ex),
        .reg_branch_out(reg_branch_ex)
    );


    // ========== ex-stage forwarding: alu operands ==========
    // Encoding:
    // 00 = Register file
    // 01 = EX/MEM
    // 10 = MEM/WB
    always_comb begin
        case (forward_a)
            2'b00: forward_data_a = read_data1_ex;
            2'b01: forward_data_a = alu_result_mem;
            2'b10: forward_data_a = wb_data;
            default: forward_data_a = read_data1_ex;
        endcase
    end

    always_comb begin
        case (forward_b)
            2'b00: forward_data_b = read_data2_ex;
            2'b01: forward_data_b = alu_result_mem;
            2'b10: forward_data_b = wb_data;
            default: forward_data_b = read_data2_ex;
        endcase
    end

    assign alu_input_a = forward_data_a;

    mux2_64 alu_mux (
        .a(forward_data_b),
        .b(immediate_ex),
        .sel(alu_src_ex),
        .y(alu_input_b)
    );

    // Store data is carried through EX/MEM.
    assign store_data_ex = forward_data_b;


    // ========== execute ==========

    alu alu_1 (
        .A(alu_input_a),
        .B(alu_input_b),
        .cntrl(alu_op_ex),
        .result(alu_result_ex),
        .negative(alu_negative),
        .zero(alu_zero),
        .overflow(alu_overflow),
        .carry_out(alu_carry)
    );

    // Effective address for LDUR / STUR
    assign mem_address_ex = forward_data_a + immediate_ex;


    // ========== ex/mem pipeline register ==========

    ex_mem ex_mem_1 (
        .clk(clk),
        .reset(reset),

        .alu_result_in(alu_result_ex),
        .mem_address_in(mem_address_ex),
        .write_data_in(store_data_ex),
        .rd_in(rd_ex),

        .reg_write_in(reg_write_ex),
        .mem_read_in(mem_read_ex),
        .mem_write_in(mem_write_ex),
        .mem_to_reg_in(mem_to_reg_ex),

        .alu_result_out(alu_result_mem),
        .mem_address_out(mem_address_mem),
        .write_data_out(write_data_mem),
        .rd_out(rd_mem),

        .reg_write_out(reg_write_mem),
        .mem_read_out(mem_read_mem),
        .mem_write_out(mem_write_mem),
        .mem_to_reg_out(mem_to_reg_mem)
    );

    always_ff @(posedge clk) begin
        if (reset) begin
            link_mem <= 1'b0;
            link_value_mem <= 64'b0;
        end else begin
            link_mem <= link_ex;
            link_value_mem <= pc_ex + 64'd4;
        end
    end


    // ========== memory access ==========

    datamem dmem (
        .address(mem_address_mem),
        .write_enable(mem_write_mem),
        .read_enable(mem_read_mem),
        .write_data(write_data_mem),
        .clk(clk),
        .xfer_size(4'd8),
        .read_data(mem_read_data)
    );


    // ========== mem/wb pipeline register ==========

    mem_wb mem_wb_1 (
        .clk(clk),
        .reset(reset),

        .alu_result_in(alu_result_mem),
        .mem_data_in(mem_read_data),
        .rd_in(rd_mem),

        .reg_write_in(reg_write_mem),
        .mem_to_reg_in(mem_to_reg_mem),

        .alu_result_out(alu_result_wb),
        .mem_data_out(mem_data_wb),
        .rd_out(rd_wb),

        .reg_write_out(reg_write_wb),
        .mem_to_reg_out(mem_to_reg_wb)
    );

    always_ff @(posedge clk) begin
        if (reset) begin
            link_wb <= 1'b0;
            link_value_wb <= 64'b0;
        end else begin
            link_wb <= link_mem;
            link_value_wb <= link_value_mem;
        end
    end


    // ========== write back ==========

    mux2_64 wb_mux (
        .a(alu_result_wb),
        .b(mem_data_wb),
        .sel(mem_to_reg_wb),
        .y(wb_data_base)
    );

    always_comb begin
        wb_data = link_wb ? link_value_wb : wb_data_base;
    end


    // ========== condition flags ==========

    always_ff @(posedge clk) begin
        if (reset) begin
            negative_flag <= 1'b0;
            overflow_flag <= 1'b0;
        end
        else if (flags_write_ex) begin
            negative_flag <= alu_negative;
            overflow_flag <= alu_overflow;
        end
    end

endmodule // end cpu
