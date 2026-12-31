// RV64I 5段パイプライン CPU コア（IF / ID / EX / MEM / WB）+ M-mode 例外
//
// - メモリ IF は valid/ready。valid=1 の間、ready=1 になるまでアドレス等は変化しない。
//   rdata は ready=1 のサイクルで有効であること（0 ウェイトなら ready を 1 固定にする）。
// - データハザード: MEM/WB → EX のフォワーディング。ロードと CSR 命令の直後に結果を使う場合は 1 サイクル停止。
// - 分岐: 非成立と予測し、EX で解決（成立時は 2 命令を破棄）。
// - 例外、mret、CSR アクセス、fence.i は MEM 段で確定する（精密例外。ここより後ろの命令は副作用を持たない）。
// - dmem の待ち中はパイプライン全体を停止する。
// - RVFI は MEM 段で確定した命令を次のサイクルに出力する（rvfi_valid は 1 命令につき 1 サイクル）。
// - 例外（M-mode のみ）: 不正命令(2)、ブレークポイント(3)、ecall(11)、
//   命令/ロード/ストアのミスアライン(0/4/6)。mepc/mcause/mtval を設定して mtvec へ飛ぶ。
//   例外を起こした命令は、レジスタ・メモリ・CSR を一切更新しない。
// - CSR 命令（Zicsr）と mret に対応。割り込みは未対応（3.2 節の CLINT で追加）。
//   例外を起こした命令は rvfi_trap=1（レジスタ・メモリ更新なし、pc_wdata は mtvec）。
module cpu_core #(
    parameter logic [63:0] RESET_PC = 64'h0000_0000_8000_0000
) (
    input  logic        clk,
    input  logic        rst_n,

    output logic        imem_valid,
    input  logic        imem_ready,
    output logic [63:0] imem_addr,
    input  logic [31:0] imem_rdata,

    output logic [63:0] dmem_addr,
    output logic        dmem_re,
    output logic        dmem_we,
    output logic [7:0]  dmem_wstrb,
    output logic [63:0] dmem_wdata,
    input  logic [63:0] dmem_rdata,
    input  logic        dmem_ready,

    output logic        illegal_inst,  // デコーダが不正命令と判定（デバッグ用）
    output logic        trap_taken,    // このサイクルで例外が発生（デバッグ用）

    // RVFI（メモリ側は 64bit ワード単位: mem_addr は 8 バイト境界、mask はバイトレーン）
    output logic        rvfi_valid,
    output logic [63:0] rvfi_order,
    output logic [31:0] rvfi_insn,
    output logic        rvfi_trap,
    output logic        rvfi_halt,
    output logic        rvfi_intr,
    output logic [1:0]  rvfi_mode,
    output logic [1:0]  rvfi_ixl,
    output logic [4:0]  rvfi_rs1_addr,
    output logic [4:0]  rvfi_rs2_addr,
    output logic [63:0] rvfi_rs1_rdata,
    output logic [63:0] rvfi_rs2_rdata,
    output logic [4:0]  rvfi_rd_addr,
    output logic [63:0] rvfi_rd_wdata,
    output logic [63:0] rvfi_pc_rdata,
    output logic [63:0] rvfi_pc_wdata,
    output logic [63:0] rvfi_mem_addr,
    output logic [7:0]  rvfi_mem_rmask,
    output logic [7:0]  rvfi_mem_wmask,
    output logic [63:0] rvfi_mem_rdata,
    output logic [63:0] rvfi_mem_wdata
);
    localparam logic [63:0] CAUSE_MISALIGNED_FETCH = 64'd0;
    localparam logic [63:0] CAUSE_ILLEGAL          = 64'd2;
    localparam logic [63:0] CAUSE_BREAKPOINT       = 64'd3;
    localparam logic [63:0] CAUSE_LOAD_MISALIGNED  = 64'd4;
    localparam logic [63:0] CAUSE_STORE_MISALIGNED = 64'd6;
    localparam logic [63:0] CAUSE_ECALL_M          = 64'd11;

    // ===== パイプラインレジスタ =====
    // IF
    logic [63:0] pc, pend_pc;
    logic        pend;                 // 待ち中のフェッチがあるうちに飛び先が決まった

    // IF/ID
    logic        id_v;
    logic [63:0] id_pc;
    logic [31:0] id_inst;

    // ID/EX
    logic        ex_v, ex_reg_we, ex_b_sel_imm, ex_alu_word, ex_mem_re, ex_mem_we, ex_mem_unsigned;
    logic        ex_is_branch, ex_is_jal, ex_is_jalr, ex_is_csr, ex_is_ecall, ex_is_ebreak, ex_is_mret;
    logic        ex_is_fencei, ex_illegal, ex_uses_rs1, ex_uses_rs2;
    logic [1:0]  ex_a_sel, ex_mem_size, ex_wb_sel;
    logic [3:0]  ex_alu_op;
    logic [63:0] ex_pc, ex_imm, ex_rs1_q, ex_rs2_q;
    logic [31:0] ex_inst;

    // EX/MEM
    logic        mem_v, mem_reg_we, mem_re_q, mem_we_q, mem_unsigned_q;
    logic        mem_is_csr, mem_is_mret, mem_is_fencei, mem_illegal, mem_exc, mem_uses_rs1, mem_uses_rs2;
    logic [1:0]  mem_size_q, mem_wb_sel;
    logic [63:0] mem_pc, mem_alu_y, mem_rs1, mem_rs2, mem_next_pc, mem_cause, mem_tval;
    logic [31:0] mem_inst;

    // MEM/WB
    logic        wb_we;
    logic [4:0]  wb_rd;
    logic [63:0] wb_data;

    // ===== 制御 =====
    logic        mem_stall;            // dmem の応答待ち
    logic        load_use;             // ID の命令が EX のロード/CSR の結果を使う
    logic        ex_redirect, mem_redirect, redirect;
    logic [63:0] ex_target, mem_target, redirect_pc;

    // ===== IF =====
    assign imem_valid = rst_n;
    assign imem_addr  = pc;

    // ===== ID =====
    logic        reg_we, b_sel_imm, alu_word, mem_re, mem_we, mem_unsigned, illegal;
    logic        is_branch, is_jal, is_jalr, is_csr, is_ecall, is_ebreak, is_mret, is_fencei;
    logic [1:0]  a_sel, mem_size, wb_sel;
    logic [3:0]  alu_op;
    logic [63:0] imm, rs1_d, rs2_d;
    logic        uses_rs1, uses_rs2;

    decoder u_decoder (
        .inst(id_inst), .reg_we(reg_we), .a_sel(a_sel), .b_sel_imm(b_sel_imm),
        .alu_op(alu_op), .alu_word(alu_word), .mem_re(mem_re), .mem_we(mem_we),
        .mem_size(mem_size), .mem_unsigned(mem_unsigned), .wb_sel(wb_sel),
        .is_branch(is_branch), .is_jal(is_jal), .is_jalr(is_jalr),
        .is_csr(is_csr), .is_ecall(is_ecall), .is_ebreak(is_ebreak), .is_mret(is_mret),
        .illegal(illegal)
    );

    imm_gen u_imm_gen (.inst(id_inst), .imm(imm));

    regfile #(.BYPASS(1'b1)) u_regfile (
        .clk(clk), .we(wb_we), .waddr(wb_rd), .wdata(wb_data),
        .raddr1(id_inst[19:15]), .raddr2(id_inst[24:20]), .rdata1(rs1_d), .rdata2(rs2_d)
    );

    assign is_fencei = (id_inst[6:0] == 7'b0001111) && (id_inst[14:12] == 3'b001);

    // rs1/rs2 を読む命令かどうか（ハザード検出と RVFI 用）
    always_comb begin
        case (id_inst[6:0])
            7'b0110011, 7'b0111011:                         begin uses_rs1 = 1'b1; uses_rs2 = 1'b1; end // OP, OP-32
            7'b0010011, 7'b0011011, 7'b0000011, 7'b1100111: begin uses_rs1 = 1'b1; uses_rs2 = 1'b0; end // OP-IMM(-32), LOAD, JALR
            7'b0100011, 7'b1100011:                         begin uses_rs1 = 1'b1; uses_rs2 = 1'b1; end // STORE, BRANCH
            7'b1110011:                                     begin uses_rs1 = is_csr & ~id_inst[14]; uses_rs2 = 1'b0; end
            default:                                        begin uses_rs1 = 1'b0; uses_rs2 = 1'b0; end
        endcase
        if (illegal) begin uses_rs1 = 1'b0; uses_rs2 = 1'b0; end
    end

    assign load_use = id_v & ex_v & (ex_mem_re | ex_is_csr) & (ex_inst[11:7] != 5'd0) &
                      ((uses_rs1 & (id_inst[19:15] == ex_inst[11:7])) |
                       (uses_rs2 & (id_inst[24:20] == ex_inst[11:7])));

    // ===== EX =====
    logic [63:0] fwd_rs1, fwd_rs2, alu_a, alu_b, alu_y, mem_result;
    logic        br_taken, jump_taken, fetch_misaligned, misaligned_addr;
    logic [63:0] jump_target;
    logic        exc;
    logic [63:0] exc_cause, exc_tval;

    // フォワーディング（新しい MEM を優先）。ロード/CSR は load_use で止めるので MEM からは転送されない
    always_comb begin
        fwd_rs1 = ex_rs1_q;
        fwd_rs2 = ex_rs2_q;
        if (wb_we && wb_rd != 5'd0 && wb_rd == ex_inst[19:15]) fwd_rs1 = wb_data;
        if (wb_we && wb_rd != 5'd0 && wb_rd == ex_inst[24:20]) fwd_rs2 = wb_data;
        if (mem_v && mem_reg_we && mem_inst[11:7] != 5'd0) begin
            if (mem_inst[11:7] == ex_inst[19:15]) fwd_rs1 = mem_result;
            if (mem_inst[11:7] == ex_inst[24:20]) fwd_rs2 = mem_result;
        end
    end

    always_comb begin
        case (ex_a_sel)
            2'd1:    alu_a = ex_pc;
            2'd2:    alu_a = 64'd0;
            default: alu_a = fwd_rs1;
        endcase
        alu_b = ex_b_sel_imm ? ex_imm : fwd_rs2;
    end

    alu u_alu (.a(alu_a), .b(alu_b), .op(ex_alu_op), .word(ex_alu_word), .y(alu_y));

    branch_cmp u_branch_cmp (.a(fwd_rs1), .b(fwd_rs2), .funct3(ex_inst[14:12]), .taken(br_taken));

    assign jump_taken       = ex_is_jal | ex_is_jalr | (ex_is_branch & br_taken);
    assign jump_target      = ex_is_jalr ? {alu_y[63:1], 1'b0} : alu_y;
    assign fetch_misaligned = jump_taken & (jump_target[1:0] != 2'b00);

    always_comb begin
        case (ex_mem_size)
            2'd1:    misaligned_addr = alu_y[0];
            2'd2:    misaligned_addr = |alu_y[1:0];
            2'd3:    misaligned_addr = |alu_y[2:0];
            default: misaligned_addr = 1'b0;
        endcase

        exc       = 1'b1;
        exc_cause = CAUSE_ILLEGAL;
        exc_tval  = 64'd0;
        if (ex_illegal) begin
            exc_tval = {32'd0, ex_inst};
        end else if (ex_is_ecall) begin
            exc_cause = CAUSE_ECALL_M;
        end else if (ex_is_ebreak) begin
            exc_cause = CAUSE_BREAKPOINT;       exc_tval = ex_pc;
        end else if (fetch_misaligned) begin
            exc_cause = CAUSE_MISALIGNED_FETCH; exc_tval = jump_target;
        end else if (ex_mem_re & misaligned_addr) begin
            exc_cause = CAUSE_LOAD_MISALIGNED;  exc_tval = alu_y;
        end else if (ex_mem_we & misaligned_addr) begin
            exc_cause = CAUSE_STORE_MISALIGNED; exc_tval = alu_y;
        end else begin
            exc = 1'b0;
        end
    end

    assign ex_redirect = ex_v & jump_taken & ~fetch_misaligned;
    assign ex_target   = jump_target;

    // ===== MEM（命令が確定する段）=====
    logic [63:0] load_data, lsu_wdata, csr_rdata, csr_src, csr_new, mtvec_target, mepc_out;
    logic [7:0]  lsu_wstrb;
    logic        csr_illegal, csr_write_attempt, trap, retire;

    assign retire = mem_v & ~mem_stall;

    // funct3[2]=1 は即値版（uimm = inst[19:15]）。funct3[1:0]: 01=RW, 10=RS, 11=RC
    assign csr_src = mem_inst[14] ? {59'd0, mem_inst[19:15]} : mem_rs1;
    // CSRRS/CSRRC は rs1(uimm)=0 のとき書き込まない
    assign csr_write_attempt = mem_is_csr & ((mem_inst[13:12] == 2'b01) | (mem_inst[19:15] != 5'd0));
    always_comb begin
        case (mem_inst[13:12])
            2'b01:   csr_new = csr_src;
            2'b10:   csr_new = csr_rdata | csr_src;
            default: csr_new = csr_rdata & ~csr_src;
        endcase
    end

    assign trap = mem_v & (mem_exc | (mem_is_csr & csr_illegal));

    csr_file u_csr (
        .clk(clk), .rst_n(rst_n),
        .csr_addr(mem_inst[31:20]), .csr_write_attempt(csr_write_attempt),
        .csr_wen(retire & csr_write_attempt & ~trap), .csr_wdata(csr_new),
        .csr_rdata(csr_rdata), .csr_illegal(csr_illegal),
        .trap_en(retire & trap), .trap_pc(mem_pc),
        .trap_cause(mem_exc ? mem_cause : CAUSE_ILLEGAL),
        .trap_tval(mem_exc ? mem_tval : {32'd0, mem_inst}),
        .mret_en(retire & mem_is_mret & ~trap),
        .mtvec_target(mtvec_target), .mepc_out(mepc_out)
    );

    lsu u_lsu (
        .addr(mem_alu_y[2:0]), .size(mem_size_q), .is_unsigned(mem_unsigned_q),
        .store_data(mem_rs2), .mem_rdata(dmem_rdata),
        .load_data(load_data), .wstrb(lsu_wstrb), .wdata(lsu_wdata)
    );

    // 例外を起こす命令は dmem にアクセスしない
    assign dmem_addr  = mem_alu_y;
    assign dmem_re    = mem_v & mem_re_q & ~trap;
    assign dmem_we    = mem_v & mem_we_q & ~trap;
    assign dmem_wstrb = dmem_we ? lsu_wstrb : 8'd0;
    assign dmem_wdata = lsu_wdata;
    assign mem_stall  = (dmem_re | dmem_we) & ~dmem_ready;

    always_comb begin
        case (mem_wb_sel)
            2'd1:    mem_result = load_data;
            2'd2:    mem_result = mem_pc + 64'd4;
            2'd3:    mem_result = csr_rdata;
            default: mem_result = mem_alu_y;
        endcase
    end

    assign mem_redirect = mem_v & (trap | mem_is_mret | mem_is_fencei);
    assign mem_target   = trap ? mtvec_target : mem_is_mret ? mepc_out : mem_pc + 64'd4;

    assign redirect    = ~mem_stall & (mem_redirect | ex_redirect);
    assign redirect_pc = mem_redirect ? mem_target : ex_target;

    assign illegal_inst = mem_v & mem_illegal;
    assign trap_taken   = retire & trap;

    logic rd_write;
    assign rd_write = mem_reg_we & ~trap & (mem_inst[11:7] != 5'd0);

    // ===== パイプラインの更新 =====
    // PC と IF/ID
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc      <= RESET_PC;
            pend    <= 1'b0;
            pend_pc <= 64'd0;
            id_v    <= 1'b0;
            id_pc   <= 64'd0;
            id_inst <= 32'd0;
        end else if (redirect) begin
            id_v <= 1'b0;
            if (imem_ready) begin
                pc   <= redirect_pc;
                pend <= 1'b0;
            end else begin              // 応答が来るまでアドレスは変えない
                pend    <= 1'b1;
                pend_pc <= redirect_pc;
            end
        end else if (pend) begin
            if (!mem_stall) id_v <= 1'b0;
            if (imem_ready) begin       // 届いた命令は捨てる
                pc   <= pend_pc;
                pend <= 1'b0;
            end
        end else if (!mem_stall && !load_use) begin
            id_v <= imem_ready;
            if (imem_ready) begin
                id_pc   <= pc;
                id_inst <= imem_rdata;
                pc      <= pc + 64'd4;
            end
        end
    end

    // ID/EX、EX/MEM、MEM/WB
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ex_v  <= 1'b0;
            mem_v <= 1'b0;
            wb_we <= 1'b0;
        end else if (!mem_stall) begin
            ex_v  <= id_v & ~load_use & ~redirect;
            mem_v <= ex_v & ~mem_redirect;
            wb_we <= mem_v & rd_write;
        end
    end

    // データ側は valid ビットで守るのでリセット不要
    always_ff @(posedge clk) begin
        if (!mem_stall) begin
            ex_pc <= id_pc;  ex_inst <= id_inst;  ex_imm <= imm;
            ex_rs1_q <= rs1_d;  ex_rs2_q <= rs2_d;
            ex_reg_we <= reg_we;  ex_a_sel <= a_sel;  ex_b_sel_imm <= b_sel_imm;
            ex_alu_op <= alu_op;  ex_alu_word <= alu_word;
            ex_mem_re <= mem_re;  ex_mem_we <= mem_we;  ex_mem_size <= mem_size;
            ex_mem_unsigned <= mem_unsigned;  ex_wb_sel <= wb_sel;
            ex_is_branch <= is_branch;  ex_is_jal <= is_jal;  ex_is_jalr <= is_jalr;
            ex_is_csr <= is_csr;  ex_is_ecall <= is_ecall;  ex_is_ebreak <= is_ebreak;
            ex_is_mret <= is_mret;  ex_is_fencei <= is_fencei;  ex_illegal <= illegal;
            ex_uses_rs1 <= uses_rs1;  ex_uses_rs2 <= uses_rs2;

            mem_pc <= ex_pc;  mem_inst <= ex_inst;  mem_alu_y <= alu_y;
            mem_rs1 <= fwd_rs1;  mem_rs2 <= fwd_rs2;
            mem_next_pc <= jump_taken ? jump_target : ex_pc + 64'd4;
            mem_reg_we <= ex_reg_we;  mem_re_q <= ex_mem_re;  mem_we_q <= ex_mem_we;
            mem_size_q <= ex_mem_size;  mem_unsigned_q <= ex_mem_unsigned;  mem_wb_sel <= ex_wb_sel;
            mem_is_csr <= ex_is_csr;  mem_is_mret <= ex_is_mret;  mem_is_fencei <= ex_is_fencei;
            mem_illegal <= ex_illegal;  mem_exc <= exc;  mem_cause <= exc_cause;  mem_tval <= exc_tval;
            mem_uses_rs1 <= ex_uses_rs1;  mem_uses_rs2 <= ex_uses_rs2;

            wb_rd <= mem_inst[11:7];  wb_data <= mem_result;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rvfi_valid     <= 1'b0;
            rvfi_order     <= 64'd0;
            rvfi_insn      <= 32'd0;
            rvfi_trap      <= 1'b0;
            rvfi_rs1_addr  <= 5'd0;
            rvfi_rs2_addr  <= 5'd0;
            rvfi_rs1_rdata <= 64'd0;
            rvfi_rs2_rdata <= 64'd0;
            rvfi_rd_addr   <= 5'd0;
            rvfi_rd_wdata  <= 64'd0;
            rvfi_pc_rdata  <= 64'd0;
            rvfi_pc_wdata  <= 64'd0;
            rvfi_mem_addr  <= 64'd0;
            rvfi_mem_rmask <= 8'd0;
            rvfi_mem_wmask <= 8'd0;
            rvfi_mem_rdata <= 64'd0;
            rvfi_mem_wdata <= 64'd0;
        end else begin
            rvfi_valid <= retire;
            if (rvfi_valid) rvfi_order <= rvfi_order + 64'd1;
            // 命令がないサイクルは直前の値を保持する
            if (retire) begin
                rvfi_insn      <= mem_inst;
                rvfi_trap      <= trap;
                rvfi_rs1_addr  <= mem_uses_rs1 ? mem_inst[19:15] : 5'd0;
                rvfi_rs2_addr  <= mem_uses_rs2 ? mem_inst[24:20] : 5'd0;
                rvfi_rs1_rdata <= mem_uses_rs1 ? mem_rs1 : 64'd0;
                rvfi_rs2_rdata <= mem_uses_rs2 ? mem_rs2 : 64'd0;
                rvfi_rd_addr   <= rd_write ? mem_inst[11:7] : 5'd0;
                rvfi_rd_wdata  <= rd_write ? mem_result : 64'd0;
                rvfi_pc_rdata  <= mem_pc;
                rvfi_pc_wdata  <= (trap | mem_is_mret) ? mem_target : mem_next_pc;
                // メモリを使わない命令（または例外）ではメモリ関連の出力をすべて 0 にする
                rvfi_mem_addr  <= (dmem_re | dmem_we) ? {mem_alu_y[63:3], 3'b000} : 64'd0;
                rvfi_mem_rmask <= dmem_re ? lsu_wstrb : 8'd0;
                rvfi_mem_wmask <= dmem_we ? lsu_wstrb : 8'd0;
                rvfi_mem_rdata <= dmem_re ? dmem_rdata : 64'd0;
                rvfi_mem_wdata <= dmem_we ? lsu_wdata : 64'd0;
            end
        end
    end

    // 現状は常に M-mode・RV64・割り込みなし・停止なし
    assign rvfi_halt = 1'b0;
    assign rvfi_intr = 1'b0;
    assign rvfi_mode = 2'd3;
    assign rvfi_ixl  = 2'd2;
endmodule
